//! Bounded callback reordering for XMage's per-session message IDs.
//!
//! XMage assigns a monotonically increasing ID when it enqueues each callback.
//! Some callback categories may be sent asynchronously, so arrival order is not
//! always application order. The caller owns the gap timer; this type never
//! silently drops a missing range or waits forever.

use std::collections::BTreeMap;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct ReorderLimits {
    /// Maximum number of callbacks held while waiting for a gap.
    pub max_pending: usize,
    /// Reject a callback this far ahead of the next expected ID.
    pub max_gap: u32,
    /// Maximum retained payload bytes held while waiting for a gap.
    pub max_pending_bytes: usize,
}

impl Default for ReorderLimits {
    fn default() -> Self {
        Self {
            max_pending: 256,
            max_gap: 512,
            max_pending_bytes: 32 * 1024 * 1024,
        }
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum OfferDisposition {
    /// The callback was delivered, together with any contiguous callbacks it released.
    Delivered,
    /// The callback is waiting behind a missing message ID.
    Buffered { missing_id: i64 },
    /// This message ID is already waiting in the buffer.
    Duplicate,
    /// This message ID is older than the next expected ID.
    Stale,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum GapDisposition {
    /// There was no pending callback behind a gap.
    NoGap,
    /// Advanced over the missing interval and delivered the now-contiguous callbacks.
    Skipped {
        first_missing: i64,
        last_missing: i64,
    },
}

#[derive(Debug, Eq, PartialEq)]
pub struct OfferResult<T> {
    pub disposition: OfferDisposition,
    pub delivered: Vec<T>,
}

/// The callback that could not be accepted is returned to the caller. This lets
/// the session apply backpressure or reconnect without losing a prompt.
#[derive(Debug, Eq, PartialEq)]
pub struct OfferError<T> {
    pub kind: ReorderError,
    pub callback: T,
}

#[derive(Debug, Eq, PartialEq)]
pub struct GapResult<T> {
    pub disposition: GapDisposition,
    pub delivered: Vec<T>,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum ReorderError {
    /// XMage callback message IDs are positive; zero or negative values signal
    /// malformed data or a callback session that has lost synchronization.
    InvalidMessageId { received: i32 },
    /// A far-future ID is likely a corrupt frame or a session-counter mismatch.
    GapTooLarge { expected: i64, received: i32 },
    /// Buffer is full. The caller must apply backpressure or reconnect; it must
    /// not discard a prompt or table transition to make room.
    BufferFull { capacity: usize },
    /// The retained payload byte budget would be exceeded.
    ByteBudgetExceeded {
        limit: usize,
        pending: usize,
        incoming: usize,
    },
}

/// A single authenticated session's callback ordering state.
///
/// Start each new XMage session with `new(1, ...)`: the upstream counter starts
/// at zero and increments immediately before assigning the first callback.
pub struct CallbackReorderBuffer<T> {
    next_expected: i64,
    limits: ReorderLimits,
    pending: BTreeMap<i32, (usize, T)>,
    pending_bytes: usize,
}

impl<T> CallbackReorderBuffer<T> {
    pub fn new(first_message_id: i32, limits: ReorderLimits) -> Self {
        Self {
            next_expected: i64::from(first_message_id),
            limits,
            pending: BTreeMap::new(),
            pending_bytes: 0,
        }
    }

    pub fn expected_message_id(&self) -> i64 {
        self.next_expected
    }

    pub fn pending_len(&self) -> usize {
        self.pending.len()
    }

    pub fn is_empty(&self) -> bool {
        self.pending.is_empty()
    }

    /// Whether offering this message ID would retain a new callback. Stale
    /// callbacks and IDs already waiting behind a gap are ignored by the
    /// ordering layer and therefore do not consume dispatcher capacity.
    pub fn would_retain(&self, message_id: i32) -> bool {
        let received = i64::from(message_id);
        received >= self.next_expected
            && !(received > self.next_expected && self.pending.contains_key(&message_id))
    }

    /// Whether this message fills the current gap and releases buffered work.
    /// Dispatchers should reserve capacity for this one callback so a full
    /// queue of later IDs cannot deadlock waiting for the missing ID.
    pub fn would_release_pending(&self, message_id: i32) -> bool {
        i64::from(message_id) == self.next_expected && !self.pending.is_empty()
    }

    pub fn pending_bytes(&self) -> usize {
        self.pending_bytes
    }

    /// Offer one callback when its retained size is not relevant to the caller.
    /// Prefer offer_sized for raw wire callbacks.
    pub fn offer(&mut self, message_id: i32, callback: T) -> Result<OfferResult<T>, OfferError<T>> {
        self.offer_sized(message_id, callback, 0)
    }

    /// Offer one callback while accounting its retained serialized and projected
    /// payload bytes. In-order callbacks are delivered immediately and do not
    /// consume the pending budget.
    pub fn offer_sized(
        &mut self,
        message_id: i32,
        callback: T,
        retained_bytes: usize,
    ) -> Result<OfferResult<T>, OfferError<T>> {
        if message_id <= 0 {
            return Err(OfferError {
                kind: ReorderError::InvalidMessageId {
                    received: message_id,
                },
                callback,
            });
        }

        let received = i64::from(message_id);

        if received < self.next_expected {
            return Ok(OfferResult {
                disposition: OfferDisposition::Stale,
                delivered: Vec::new(),
            });
        }

        if received > self.next_expected {
            let distance = received - self.next_expected;
            if distance > i64::from(self.limits.max_gap) {
                return Err(OfferError {
                    kind: ReorderError::GapTooLarge {
                        expected: self.next_expected,
                        received: message_id,
                    },
                    callback,
                });
            }

            if self.pending.contains_key(&message_id) {
                return Ok(OfferResult {
                    disposition: OfferDisposition::Duplicate,
                    delivered: Vec::new(),
                });
            }

            if self.pending.len() >= self.limits.max_pending {
                return Err(OfferError {
                    kind: ReorderError::BufferFull {
                        capacity: self.limits.max_pending,
                    },
                    callback,
                });
            }

            if retained_bytes
                > self
                    .limits
                    .max_pending_bytes
                    .saturating_sub(self.pending_bytes)
            {
                return Err(OfferError {
                    kind: ReorderError::ByteBudgetExceeded {
                        limit: self.limits.max_pending_bytes,
                        pending: self.pending_bytes,
                        incoming: retained_bytes,
                    },
                    callback,
                });
            }

            self.pending.insert(message_id, (retained_bytes, callback));
            self.pending_bytes += retained_bytes;
            return Ok(OfferResult {
                disposition: OfferDisposition::Buffered {
                    missing_id: self.next_expected,
                },
                delivered: Vec::new(),
            });
        }

        let mut delivered = Vec::with_capacity(1 + self.pending.len());
        delivered.push(callback);
        self.advance_expected();
        self.drain_contiguous(&mut delivered);

        Ok(OfferResult {
            disposition: OfferDisposition::Delivered,
            delivered,
        })
    }

    /// Called by the session's gap timer after its configured timeout. It
    /// advances to the first buffered ID and drains the contiguous run.
    pub fn skip_expired_gap(&mut self) -> Result<GapResult<T>, ReorderError> {
        self.skip_expired_gap_before_id(None)
    }

    /// Advance over a timed-out gap without stepping over a callback that has
    /// already been received but is temporarily held outside this buffer.
    /// Earlier pending callbacks are still released so the application can
    /// drain capacity and accept the protected callback on the next retry.
    pub fn skip_expired_gap_before(
        &mut self,
        protected_message_id: i32,
    ) -> Result<GapResult<T>, ReorderError> {
        if protected_message_id <= 0 {
            return Err(ReorderError::InvalidMessageId {
                received: protected_message_id,
            });
        }
        self.skip_expired_gap_before_id(Some(i64::from(protected_message_id)))
    }

    fn skip_expired_gap_before_id(
        &mut self,
        protected_message_id: Option<i64>,
    ) -> Result<GapResult<T>, ReorderError> {
        if protected_message_id.is_some_and(|protected| protected <= self.next_expected) {
            return Ok(GapResult {
                disposition: GapDisposition::NoGap,
                delivered: Vec::new(),
            });
        }

        let Some((&first_available, _)) = self.pending.first_key_value() else {
            return Ok(GapResult {
                disposition: GapDisposition::NoGap,
                delivered: Vec::new(),
            });
        };

        if i64::from(first_available) <= self.next_expected {
            let mut delivered = Vec::new();
            self.drain_contiguous(&mut delivered);
            return Ok(GapResult {
                disposition: GapDisposition::NoGap,
                delivered,
            });
        }

        let first_missing = self.next_expected;
        let first_available = i64::from(first_available);
        let target = protected_message_id
            .filter(|protected| *protected < first_available)
            .unwrap_or(first_available);
        let last_missing = target - 1;
        self.next_expected = target;

        let mut delivered = Vec::with_capacity(self.pending.len());
        self.drain_contiguous(&mut delivered);

        Ok(GapResult {
            disposition: GapDisposition::Skipped {
                first_missing,
                last_missing,
            },
            delivered,
        })
    }

    fn advance_expected(&mut self) {
        // Keep this as i64 so MAX + 1 can represent an exhausted i32 sequence
        // without wrapping. Every possible incoming Java int is then stale.
        self.next_expected += 1;
    }

    fn drain_contiguous(&mut self, delivered: &mut Vec<T>) {
        while let Ok(next_id) = i32::try_from(self.next_expected) {
            let Some((retained_bytes, callback)) = self.pending.remove(&next_id) else {
                break;
            };
            self.pending_bytes -= retained_bytes;
            delivered.push(callback);
            self.advance_expected();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn buffer() -> CallbackReorderBuffer<i32> {
        CallbackReorderBuffer::new(
            1,
            ReorderLimits {
                max_pending: 2,
                max_gap: 4,
                max_pending_bytes: 1024,
            },
        )
    }

    #[test]
    fn rejects_nonpositive_message_ids_instead_of_treating_them_as_stale() {
        let mut order = buffer();
        for message_id in [0, -1, i32::MIN] {
            assert_eq!(
                order.offer(message_id, message_id),
                Err(OfferError {
                    kind: ReorderError::InvalidMessageId {
                        received: message_id,
                    },
                    callback: message_id,
                })
            );
        }
        assert_eq!(order.expected_message_id(), 1);
        assert!(order.is_empty());
    }

    #[test]
    fn holds_out_of_order_callbacks_until_the_gap_arrives() {
        let mut order = buffer();

        let later = order.offer(3, 30).unwrap();
        assert_eq!(
            later.disposition,
            OfferDisposition::Buffered { missing_id: 1 }
        );
        assert!(later.delivered.is_empty());

        assert_eq!(order.offer(1, 10).unwrap().delivered, [10]);
        let second = order.offer(2, 20).unwrap();
        assert_eq!(second.delivered, [20, 30]);
        assert_eq!(order.expected_message_id(), 4);
        assert!(order.is_empty());
    }

    #[test]
    fn duplicate_and_late_callbacks_are_classified_without_replay() {
        let mut order = buffer();

        assert_eq!(
            order.offer(2, 20).unwrap().disposition,
            OfferDisposition::Buffered { missing_id: 1 }
        );
        assert_eq!(
            order.offer(2, 999).unwrap().disposition,
            OfferDisposition::Duplicate
        );
        assert_eq!(order.offer(1, 10).unwrap().delivered, [10, 20]);
        assert_eq!(
            order.offer(1, 777).unwrap().disposition,
            OfferDisposition::Stale
        );
    }

    #[test]
    fn expired_gap_stops_before_a_retained_callback_and_retries_it_in_order() {
        let mut order = buffer();
        assert_eq!(
            order.offer(3, "third").unwrap().disposition,
            OfferDisposition::Buffered { missing_id: 1 }
        );

        let first_gap = order.skip_expired_gap_before(2).unwrap();
        assert_eq!(
            first_gap.disposition,
            GapDisposition::Skipped {
                first_missing: 1,
                last_missing: 1,
            }
        );
        assert!(first_gap.delivered.is_empty());
        assert_eq!(order.expected_message_id(), 2);
        assert_eq!(order.pending_len(), 1);

        assert_eq!(
            order.skip_expired_gap_before(2).unwrap().disposition,
            GapDisposition::NoGap
        );
        assert_eq!(order.expected_message_id(), 2);

        let retried = order.offer(2, "second").unwrap();
        assert_eq!(retried.delivered, ["second", "third"]);
        assert_eq!(order.expected_message_id(), 4);
        assert!(order.is_empty());
    }

    #[test]
    fn expired_gap_releases_earlier_pending_callbacks_before_a_later_retained_id() {
        let mut order = buffer();
        assert_eq!(
            order.offer(2, "second").unwrap().disposition,
            OfferDisposition::Buffered { missing_id: 1 }
        );

        let gap = order.skip_expired_gap_before(4).unwrap();
        assert_eq!(
            gap.disposition,
            GapDisposition::Skipped {
                first_missing: 1,
                last_missing: 1,
            }
        );
        assert_eq!(gap.delivered, ["second"]);
        assert_eq!(order.expected_message_id(), 3);
        assert!(order.is_empty());
    }

    #[test]
    fn expired_gap_is_explicit_and_reports_the_missing_range() {
        let mut order = buffer();
        order.offer(4, 40).unwrap();
        order.offer(5, 50).unwrap();

        let gap = order.skip_expired_gap().unwrap();
        assert_eq!(
            gap.disposition,
            GapDisposition::Skipped {
                first_missing: 1,
                last_missing: 3,
            }
        );
        assert_eq!(gap.delivered, [40, 50]);
        assert_eq!(order.expected_message_id(), 6);
    }

    #[test]
    fn full_buffer_returns_backpressure_instead_of_dropping() {
        let mut order = buffer();
        order.offer(3, 30).unwrap();
        order.offer(4, 40).unwrap();

        assert_eq!(
            order.offer(5, 50),
            Err(OfferError {
                kind: ReorderError::BufferFull { capacity: 2 },
                callback: 50,
            })
        );
        assert_eq!(order.pending_len(), 2);
    }

    #[test]
    fn byte_budget_rejects_without_losing_callback_and_releases_on_drain() {
        let mut order = CallbackReorderBuffer::new(
            1,
            ReorderLimits {
                max_pending: 4,
                max_gap: 8,
                max_pending_bytes: 4,
            },
        );

        order.offer_sized(3, 30, 3).unwrap();
        assert_eq!(order.pending_bytes(), 3);
        assert_eq!(
            order.offer_sized(4, 40, 2),
            Err(OfferError {
                kind: ReorderError::ByteBudgetExceeded {
                    limit: 4,
                    pending: 3,
                    incoming: 2,
                },
                callback: 40,
            })
        );

        assert_eq!(order.offer_sized(1, 10, 0).unwrap().delivered, [10]);
        assert_eq!(order.offer_sized(2, 20, 1).unwrap().delivered, [20, 30]);
        assert_eq!(order.pending_bytes(), 0);
    }

    #[test]
    fn implausibly_far_ahead_callback_is_rejected() {
        let mut order = buffer();
        assert_eq!(
            order.offer(6, 60),
            Err(OfferError {
                kind: ReorderError::GapTooLarge {
                    expected: 1,
                    received: 6,
                },
                callback: 60,
            })
        );
        assert!(order.is_empty());
    }
}
