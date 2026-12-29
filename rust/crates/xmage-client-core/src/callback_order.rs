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
}

impl Default for ReorderLimits {
    fn default() -> Self {
        Self {
            max_pending: 256,
            max_gap: 512,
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
    /// A far-future ID is likely a corrupt frame or a session-counter mismatch.
    GapTooLarge { expected: i64, received: i32 },
    /// Buffer is full. The caller must apply backpressure or reconnect; it must
    /// not discard a prompt or table transition to make room.
    BufferFull { capacity: usize },
    /// Message IDs are positive signed Java ints; the sequence has been exhausted.
    MessageIdExhausted,
}

/// A single authenticated session's callback ordering state.
///
/// Start each new XMage session with `new(1, ...)`: the upstream counter starts
/// at zero and increments immediately before assigning the first callback.
pub struct CallbackReorderBuffer<T> {
    next_expected: i64,
    limits: ReorderLimits,
    pending: BTreeMap<i32, T>,
}

impl<T> CallbackReorderBuffer<T> {
    pub fn new(first_message_id: i32, limits: ReorderLimits) -> Self {
        Self {
            next_expected: i64::from(first_message_id),
            limits,
            pending: BTreeMap::new(),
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

    /// Offer one callback. Only out-of-order callbacks enter the BTreeMap.
    pub fn offer(&mut self, message_id: i32, callback: T) -> Result<OfferResult<T>, OfferError<T>> {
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

            self.pending.insert(message_id, callback);
            return Ok(OfferResult {
                disposition: OfferDisposition::Buffered {
                    missing_id: self.next_expected,
                },
                delivered: Vec::new(),
            });
        }

        let mut delivered = Vec::with_capacity(1 + self.pending.len());
        delivered.push(callback);
        self.advance_expected()?;
        self.drain_contiguous(&mut delivered)?;

        Ok(OfferResult {
            disposition: OfferDisposition::Delivered,
            delivered,
        })
    }

    /// Called by the session's gap timer after its configured timeout. It
    /// advances to the first buffered ID and drains the contiguous run. The
    /// skipped interval is returned for diagnostics and metrics.
    pub fn skip_expired_gap(&mut self) -> Result<GapResult<T>, ReorderError> {
        let Some((&first_available, _)) = self.pending.first_key_value() else {
            return Ok(GapResult {
                disposition: GapDisposition::NoGap,
                delivered: Vec::new(),
            });
        };

        if i64::from(first_available) <= self.next_expected {
            let mut delivered = Vec::new();
            self.drain_contiguous(&mut delivered)?;
            return Ok(GapResult {
                disposition: GapDisposition::NoGap,
                delivered,
            });
        }

        let first_missing = self.next_expected;
        let last_missing = i64::from(first_available) - 1;
        self.next_expected = i64::from(first_available);

        let mut delivered = Vec::with_capacity(self.pending.len());
        self.drain_contiguous(&mut delivered)?;

        Ok(GapResult {
            disposition: GapDisposition::Skipped {
                first_missing,
                last_missing,
            },
            delivered,
        })
    }

    fn advance_expected(&mut self) -> Result<(), ReorderError> {
        self.next_expected += 1;
        if self.next_expected > i64::from(i32::MAX) + 1 {
            return Err(ReorderError::MessageIdExhausted);
        }
        Ok(())
    }

    fn drain_contiguous(&mut self, delivered: &mut Vec<T>) -> Result<(), ReorderError> {
        loop {
            let Ok(next_id) = i32::try_from(self.next_expected) else {
                break;
            };
            let Some(callback) = self.pending.remove(&next_id) else {
                break;
            };
            delivered.push(callback);
            self.advance_expected()?;
        }
        Ok(())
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
            },
        )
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
