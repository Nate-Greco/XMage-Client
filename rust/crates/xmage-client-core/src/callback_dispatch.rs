//! Bounded, lossless callback dispatch between the Bisocket reader and the UI model.
//!
//! This layer does not decode application DTOs or decide game semantics. It
//! orders already-decoded callbacks by XMage message ID, retains the original
//! callback envelope, and exposes a non-blocking pull API to the session task.
//! A full queue returns the incoming callback to its caller rather than
//! dropping a prompt or silently advancing the message sequence.

use std::collections::VecDeque;
use std::fmt;

use xmage_java_ser::DecodeLimits;
use xmage_jboss_remoting::CallbackSocket;

use crate::callback_decode::{
    CallbackReceiveError, DecodedClientCallback, receive_callback, receive_callback_for_session,
    try_receive_callback, try_receive_callback_for_session,
};
use crate::callback_order::{CallbackReorderBuffer, GapDisposition, ReorderError, ReorderLimits};

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct CallbackDispatchLimits {
    /// Maximum number of ordinary callbacks retained across both the ready
    /// queue and reorder buffer. One additional callback may be admitted when
    /// it fills a gap, preventing a full queue of later IDs from deadlocking.
    pub max_queued_callbacks: usize,
    /// Maximum raw serialized/projection bytes retained across both queues.
    /// A gap-filler may exceed the remaining budget by its own bounded size.
    pub max_queued_wire_bytes: usize,
    /// Estimated heap bytes retained by parsed callback object graphs, based on
    /// allocation capacities (excluding allocator metadata). A gap-filler may
    /// similarly exceed the remaining budget to release buffered callbacks.
    pub max_queued_graph_bytes: usize,
    /// Limits for callbacks waiting on an earlier message ID.
    pub reorder: ReorderLimits,
}

impl Default for CallbackDispatchLimits {
    fn default() -> Self {
        Self {
            max_queued_callbacks: 512,
            max_queued_wire_bytes: 64 * 1024 * 1024,
            max_queued_graph_bytes: 64 * 1024 * 1024,
            reorder: ReorderLimits::default(),
        }
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum CallbackDispatchDisposition {
    /// The callback and any newly contiguous callbacks are available to pop.
    Ready { released: usize },
    /// The callback is retained until the missing message ID arrives or times out.
    Buffered { missing_id: i64 },
    /// A duplicate of a callback already buffered; no additional memory retained.
    Duplicate,
    /// The callback is older than the next expected message ID.
    Stale,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum CallbackDispatchErrorKind {
    QueueFull {
        limit: usize,
    },
    WireByteBudgetExceeded {
        limit: usize,
        retained: usize,
        incoming: usize,
    },
    GraphByteBudgetExceeded {
        limit: usize,
        retained: usize,
        incoming: usize,
    },
    Reorder(ReorderError),
}

impl CallbackDispatchErrorKind {
    /// Whether the retained callback can be retried safely. Reorder errors are
    /// recoverable only when an existing timed gap can make room for it.
    pub fn is_recoverable_backpressure(&self) -> bool {
        match self {
            Self::QueueFull { limit } => *limit > 0,
            Self::WireByteBudgetExceeded { limit, incoming, .. }
            | Self::GraphByteBudgetExceeded { limit, incoming, .. } => incoming <= limit,
            Self::Reorder(ReorderError::BufferFull { capacity }) => *capacity > 0,
            Self::Reorder(ReorderError::ByteBudgetExceeded {
                limit,
                pending,
                incoming,
            }) => *pending > 0 && *incoming <= *limit,
            Self::Reorder(
                ReorderError::InvalidMessageId { .. } | ReorderError::GapTooLarge { .. }
            ) => false,
        }
    }
}

/// A rejected callback is returned intact so the session can apply backpressure,
/// close the stream, or reconnect without losing the message.
#[derive(Debug)]
pub struct CallbackDispatchError {
    pub kind: CallbackDispatchErrorKind,
    pub callback: Box<DecodedClientCallback>,
}

impl fmt::Display for CallbackDispatchError {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self.kind {
            CallbackDispatchErrorKind::QueueFull { limit } => {
                write!(formatter, "callback dispatch queue is full (limit {limit})")
            }
            CallbackDispatchErrorKind::WireByteBudgetExceeded {
                limit,
                retained,
                incoming,
            } => write!(
                formatter,
                "callback wire-byte budget exceeded (limit {limit}, retained {retained}, incoming {incoming})"
            ),
            CallbackDispatchErrorKind::GraphByteBudgetExceeded {
                limit,
                retained,
                incoming,
            } => write!(
                formatter,
                "callback graph-memory budget exceeded (limit {limit}, retained {retained}, incoming {incoming})"
            ),
            CallbackDispatchErrorKind::Reorder(error) => {
                write!(formatter, "callback reorder rejected message: {error:?}")
            }
        }
    }
}

impl std::error::Error for CallbackDispatchError {}

/// Failure while reading and dispatching one callback from a Bisocket stream.
#[derive(Debug)]
pub enum CallbackPollError {
    Receive(CallbackReceiveError),
    Dispatch(CallbackDispatchError),
}

impl fmt::Display for CallbackPollError {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Receive(error) => write!(formatter, "callback receive failed: {error}"),
            Self::Dispatch(error) => write!(formatter, "callback dispatch failed: {error}"),
        }
    }
}

impl std::error::Error for CallbackPollError {}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct CallbackDispatchResult {
    pub disposition: CallbackDispatchDisposition,
    /// Number of callbacks now available from pop_ready.
    pub ready_callbacks: usize,
    /// Total number of callbacks retained by this dispatcher.
    pub queued_callbacks: usize,
    /// Raw wire/projection bytes currently retained.
    pub queued_wire_bytes: usize,
    /// Estimated heap bytes retained by parsed callback object graphs.
    pub queued_graph_bytes: usize,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct CallbackGapResult {
    pub disposition: GapDisposition,
    /// Number of callbacks released from the reorder buffer into the ready queue.
    pub released: usize,
    pub ready_callbacks: usize,
}

/// A single XMage session's ordered callback handoff.
///
/// Construct one dispatcher per callback session, starting at message ID 1
/// unless the server session explicitly communicates another starting point.
/// offer is synchronous and non-blocking. Consumers call pop_ready from
/// their own task; no runtime or executor is imposed on the application.
pub struct CallbackDispatcher {
    limits: CallbackDispatchLimits,
    reorder: CallbackReorderBuffer<DecodedClientCallback>,
    ready: VecDeque<DecodedClientCallback>,
    queued_callbacks: usize,
    queued_wire_bytes: usize,
    queued_graph_bytes: usize,
}

impl Default for CallbackDispatcher {
    fn default() -> Self {
        Self::new(1, CallbackDispatchLimits::default())
    }
}

impl CallbackDispatcher {
    pub fn new(first_message_id: i32, limits: CallbackDispatchLimits) -> Self {
        Self {
            limits,
            reorder: CallbackReorderBuffer::new(first_message_id, limits.reorder),
            ready: VecDeque::new(),
            queued_callbacks: 0,
            queued_wire_bytes: 0,
            queued_graph_bytes: 0,
        }
    }

    /// Read, decode, and dispatch one callback from an already-open callback
    /// socket. The socket remains caller-owned so its Bisocket control peer and
    /// connection lifecycle can be managed by the session task.
    ///
    /// A Dispatch error contains the callback that was read but could not be
    /// queued. The caller must retain or retry it after consumers free capacity.
    pub fn receive_one(
        &mut self,
        socket: &mut CallbackSocket,
        decode_limits: DecodeLimits,
    ) -> Result<CallbackDispatchResult, CallbackPollError> {
        let callback =
            receive_callback(socket, decode_limits).map_err(CallbackPollError::Receive)?;
        self.offer(callback).map_err(CallbackPollError::Dispatch)
    }

    /// Blocking receive that validates the callback's InvocationRequest session.
    pub fn receive_one_for_session(
        &mut self,
        socket: &mut CallbackSocket,
        decode_limits: DecodeLimits,
        expected_session_id: &str,
    ) -> Result<CallbackDispatchResult, CallbackPollError> {
        let callback = receive_callback_for_session(socket, decode_limits, expected_session_id)
            .map_err(CallbackPollError::Receive)?;
        self.offer(callback).map_err(CallbackPollError::Dispatch)
    }

    /// Nonblocking counterpart to receive_one. Returns None when no complete
    /// callback record is currently available.
    pub fn try_receive_one(
        &mut self,
        socket: &mut CallbackSocket,
        decode_limits: DecodeLimits,
    ) -> Result<Option<CallbackDispatchResult>, CallbackPollError> {
        let Some(callback) =
            try_receive_callback(socket, decode_limits).map_err(CallbackPollError::Receive)?
        else {
            return Ok(None);
        };
        self.offer(callback)
            .map(Some)
            .map_err(CallbackPollError::Dispatch)
    }

    /// Nonblocking receive that validates the callback's InvocationRequest session.
    pub fn try_receive_one_for_session(
        &mut self,
        socket: &mut CallbackSocket,
        decode_limits: DecodeLimits,
        expected_session_id: &str,
    ) -> Result<Option<CallbackDispatchResult>, CallbackPollError> {
        let Some(callback) =
            try_receive_callback_for_session(socket, decode_limits, expected_session_id)
                .map_err(CallbackPollError::Receive)?
        else {
            return Ok(None);
        };
        self.offer(callback)
            .map(Some)
            .map_err(CallbackPollError::Dispatch)
    }

    /// Insert one decoded callback, preserving message order and applying
    /// count/byte backpressure before ownership moves into the dispatcher.
    pub fn offer(
        &mut self,
        callback: DecodedClientCallback,
    ) -> Result<CallbackDispatchResult, CallbackDispatchError> {
        let message_id = callback.envelope.message_id();
        let incoming_bytes = callback.retained_wire_bytes();
        let will_retain = self.reorder.would_retain(message_id);
        let releases_gap = self.reorder.would_release_pending(message_id);
        let incoming_graph_bytes = if will_retain {
            callback.payload_graph.estimated_heap_bytes()
        } else {
            0
        };

        // Stale and duplicate messages do not consume capacity. One missing
        // message ID may bypass the limits to release callbacks already held
        // behind its gap; this prevents a full reorder queue from deadlocking.
        if will_retain && !releases_gap && self.queued_callbacks >= self.limits.max_queued_callbacks
        {
            return Err(CallbackDispatchError {
                kind: CallbackDispatchErrorKind::QueueFull {
                    limit: self.limits.max_queued_callbacks,
                },
                callback: Box::new(callback),
            });
        }

        if will_retain
            && (incoming_bytes > self.limits.max_queued_wire_bytes
                || (!releases_gap
                    && incoming_bytes
                        > self
                            .limits
                            .max_queued_wire_bytes
                            .saturating_sub(self.queued_wire_bytes)))
        {
            return Err(CallbackDispatchError {
                kind: CallbackDispatchErrorKind::WireByteBudgetExceeded {
                    limit: self.limits.max_queued_wire_bytes,
                    retained: self.queued_wire_bytes,
                    incoming: incoming_bytes,
                },
                callback: Box::new(callback),
            });
        }

        if will_retain
            && (incoming_graph_bytes > self.limits.max_queued_graph_bytes
                || (!releases_gap
                    && incoming_graph_bytes
                        > self
                            .limits
                            .max_queued_graph_bytes
                            .saturating_sub(self.queued_graph_bytes)))
        {
            return Err(CallbackDispatchError {
                kind: CallbackDispatchErrorKind::GraphByteBudgetExceeded {
                    limit: self.limits.max_queued_graph_bytes,
                    retained: self.queued_graph_bytes,
                    incoming: incoming_graph_bytes,
                },
                callback: Box::new(callback),
            });
        }

        let offered = self
            .reorder
            .offer_sized(message_id, callback, incoming_bytes)
            .map_err(|error| CallbackDispatchError {
                kind: CallbackDispatchErrorKind::Reorder(error.kind),
                callback: Box::new(error.callback),
            })?;

        let released = offered.delivered.len();
        self.ready.extend(offered.delivered);

        if will_retain {
            self.queued_callbacks += 1;
            self.queued_wire_bytes += incoming_bytes;
            self.queued_graph_bytes = self.queued_graph_bytes.saturating_add(incoming_graph_bytes);
        }

        let disposition = match offered.disposition {
            crate::callback_order::OfferDisposition::Delivered => {
                CallbackDispatchDisposition::Ready { released }
            }
            crate::callback_order::OfferDisposition::Buffered { missing_id } => {
                CallbackDispatchDisposition::Buffered { missing_id }
            }
            crate::callback_order::OfferDisposition::Duplicate => {
                CallbackDispatchDisposition::Duplicate
            }
            crate::callback_order::OfferDisposition::Stale => CallbackDispatchDisposition::Stale,
        };

        Ok(self.snapshot(disposition))
    }

    /// Advance over a timed-out gap explicitly. The skipped ID range is
    /// returned for diagnostics; no missing message is silently fabricated.
    pub fn skip_expired_gap(&mut self) -> Result<CallbackGapResult, ReorderError> {
        let gap = self.reorder.skip_expired_gap()?;
        self.apply_gap_result(gap)
    }

    /// Skip a timeout gap only up to a callback currently held by the caller.
    pub fn skip_expired_gap_before(
        &mut self,
        protected_message_id: i32,
    ) -> Result<CallbackGapResult, ReorderError> {
        let gap = self.reorder.skip_expired_gap_before(protected_message_id)?;
        self.apply_gap_result(gap)
    }

    fn apply_gap_result(
        &mut self,
        gap: crate::callback_order::GapResult<DecodedClientCallback>,
    ) -> Result<CallbackGapResult, ReorderError> {
        let released = gap.delivered.len();
        self.ready.extend(gap.delivered);
        Ok(CallbackGapResult {
            disposition: gap.disposition,
            released,
            ready_callbacks: self.ready.len(),
        })
    }

    /// Pop the next application callback. Removing it releases queue count and
    /// wire-byte budget; raw Java serialization remains attached to the value.
    pub fn pop_ready(&mut self) -> Option<DecodedClientCallback> {
        let callback = self.ready.pop_front()?;
        self.queued_callbacks = self.queued_callbacks.saturating_sub(1);
        self.queued_wire_bytes = self
            .queued_wire_bytes
            .saturating_sub(callback.retained_wire_bytes());
        self.queued_graph_bytes = self
            .queued_graph_bytes
            .saturating_sub(callback.payload_graph.estimated_heap_bytes());
        Some(callback)
    }

    pub fn ready_len(&self) -> usize {
        self.ready.len()
    }

    pub fn pending_len(&self) -> usize {
        self.reorder.pending_len()
    }

    pub fn queued_len(&self) -> usize {
        self.queued_callbacks
    }

    pub fn queued_wire_bytes(&self) -> usize {
        self.queued_wire_bytes
    }

    pub fn queued_graph_bytes(&self) -> usize {
        self.queued_graph_bytes
    }

    pub fn expected_message_id(&self) -> i64 {
        self.reorder.expected_message_id()
    }

    pub fn is_empty(&self) -> bool {
        self.queued_callbacks == 0
    }

    fn snapshot(&self, disposition: CallbackDispatchDisposition) -> CallbackDispatchResult {
        CallbackDispatchResult {
            disposition,
            ready_callbacks: self.ready.len(),
            queued_callbacks: self.queued_callbacks,
            queued_wire_bytes: self.queued_wire_bytes,
            queued_graph_bytes: self.queued_graph_bytes,
        }
    }
}

#[cfg(test)]
mod tests {
    use bytes::Bytes;
    use xmage_java_ser::{GraphBuilder, JavaString, ObjectGraph, ValueNode};

    use super::*;
    use crate::callback::CallbackEnvelope;

    fn callback(message_id: i32, raw_bytes: &'static [u8]) -> DecodedClientCallback {
        DecodedClientCallback {
            envelope: CallbackEnvelope::new(
                "GAME_SELECT",
                message_id,
                None,
                Bytes::from_static(raw_bytes),
                None,
            ),
            payload_graph: ObjectGraph::default(),
            payload_node: None,
            payload_was_compressed: false,
            decompressed_payload_bytes: 0,
        }
    }

    fn callback_with_graph(message_id: i32, raw_bytes: &'static [u8]) -> DecodedClientCallback {
        let mut builder = GraphBuilder::new();
        let node = builder.reserve_node().unwrap();
        builder
            .define_node(
                node,
                ValueNode::String(JavaString::from("payload retained in parsed callback graph")),
            )
            .unwrap();
        builder.add_root(node).unwrap();
        DecodedClientCallback {
            envelope: CallbackEnvelope::new(
                "GAME_SELECT",
                message_id,
                None,
                Bytes::from_static(raw_bytes),
                None,
            ),
            payload_graph: builder.finish().unwrap(),
            payload_node: Some(node),
            payload_was_compressed: false,
            decompressed_payload_bytes: 0,
        }
    }

    fn limits(max_callbacks: usize, max_bytes: usize) -> CallbackDispatchLimits {
        CallbackDispatchLimits {
            max_queued_callbacks: max_callbacks,
            max_queued_wire_bytes: max_bytes,
            max_queued_graph_bytes: usize::MAX,
            reorder: ReorderLimits {
                max_pending: 4,
                max_gap: 8,
                max_pending_bytes: max_bytes,
            },
        }
    }

    #[test]
    fn retryability_distinguishes_drainable_pressure_from_unrecoverable_reorder_errors() {
        assert!(CallbackDispatchErrorKind::QueueFull { limit: 1 }
            .is_recoverable_backpressure());
        assert!(!CallbackDispatchErrorKind::QueueFull { limit: 0 }
            .is_recoverable_backpressure());
        assert!(CallbackDispatchErrorKind::WireByteBudgetExceeded {
            limit: 100,
            retained: 90,
            incoming: 20,
        }
        .is_recoverable_backpressure());
        assert!(!CallbackDispatchErrorKind::WireByteBudgetExceeded {
            limit: 100,
            retained: 0,
            incoming: 101,
        }
        .is_recoverable_backpressure());
        assert!(CallbackDispatchErrorKind::GraphByteBudgetExceeded {
            limit: 100,
            retained: 90,
            incoming: 20,
        }
        .is_recoverable_backpressure());
        assert!(!CallbackDispatchErrorKind::GraphByteBudgetExceeded {
            limit: 100,
            retained: 0,
            incoming: 101,
        }
        .is_recoverable_backpressure());

        assert!(CallbackDispatchErrorKind::Reorder(ReorderError::BufferFull {
            capacity: 8,
        })
        .is_recoverable_backpressure());
        assert!(!CallbackDispatchErrorKind::Reorder(ReorderError::BufferFull {
            capacity: 0,
        })
        .is_recoverable_backpressure());
        assert!(CallbackDispatchErrorKind::Reorder(ReorderError::ByteBudgetExceeded {
            limit: 100,
            pending: 90,
            incoming: 10,
        })
        .is_recoverable_backpressure());
        assert!(!CallbackDispatchErrorKind::Reorder(ReorderError::ByteBudgetExceeded {
            limit: 100,
            pending: 0,
            incoming: 101,
        })
        .is_recoverable_backpressure());
        assert!(!CallbackDispatchErrorKind::Reorder(ReorderError::GapTooLarge {
            expected: 1,
            received: 10_000,
        })
        .is_recoverable_backpressure());
        assert!(!CallbackDispatchErrorKind::Reorder(ReorderError::InvalidMessageId {
            received: 0,
        })
        .is_recoverable_backpressure());
    }

    #[test]
    fn callbacks_are_released_in_message_id_order() {
        let mut dispatcher = CallbackDispatcher::new(1, limits(8, 1024));

        let later = dispatcher.offer(callback(2, b"two")).unwrap();
        assert_eq!(
            later.disposition,
            CallbackDispatchDisposition::Buffered { missing_id: 1 }
        );
        assert_eq!(dispatcher.ready_len(), 0);
        assert_eq!(dispatcher.pending_len(), 1);

        let first = dispatcher.offer(callback(1, b"one")).unwrap();
        assert_eq!(
            first.disposition,
            CallbackDispatchDisposition::Ready { released: 2 }
        );
        assert_eq!(dispatcher.ready_len(), 2);
        assert_eq!(dispatcher.pop_ready().unwrap().envelope.message_id(), 1);
        assert_eq!(dispatcher.pop_ready().unwrap().envelope.message_id(), 2);
        assert!(dispatcher.is_empty());
        assert_eq!(dispatcher.queued_wire_bytes(), 0);
    }

    #[test]
    fn rejected_callback_is_returned_and_can_be_retried_after_consumption() {
        let mut dispatcher = CallbackDispatcher::new(1, limits(1, 1024));
        dispatcher.offer(callback(1, b"first")).unwrap();

        let error = dispatcher.offer(callback(2, b"second")).unwrap_err();
        assert_eq!(
            error.kind,
            CallbackDispatchErrorKind::QueueFull { limit: 1 }
        );
        assert_eq!(error.callback.envelope.message_id(), 2);

        assert_eq!(dispatcher.pop_ready().unwrap().envelope.message_id(), 1);
        dispatcher.offer(*error.callback).unwrap();
        assert_eq!(dispatcher.pop_ready().unwrap().envelope.message_id(), 2);
    }

    #[test]
    fn held_missing_callback_can_be_retried_after_a_protected_gap_skip() {
        let mut dispatcher = CallbackDispatcher::new(1, limits(1, 1024));
        dispatcher.offer(callback(3, b"third")).unwrap();

        let rejected = dispatcher.offer(callback(2, b"second")).unwrap_err();
        assert_eq!(rejected.callback.envelope.message_id(), 2);
        assert_eq!(
            rejected.kind,
            CallbackDispatchErrorKind::QueueFull { limit: 1 }
        );

        let gap = dispatcher.skip_expired_gap_before(2).unwrap();
        assert_eq!(
            gap.disposition,
            GapDisposition::Skipped {
                first_missing: 1,
                last_missing: 1,
            }
        );
        assert_eq!(dispatcher.expected_message_id(), 2);
        assert_eq!(dispatcher.pending_len(), 1);
        assert_eq!(dispatcher.ready_len(), 0);

        let retry = dispatcher.offer(*rejected.callback).unwrap();
        assert_eq!(retry.disposition, CallbackDispatchDisposition::Ready { released: 2 });
        assert_eq!(dispatcher.pop_ready().unwrap().envelope.message_id(), 2);
        assert_eq!(dispatcher.pop_ready().unwrap().envelope.message_id(), 3);
        assert_eq!(dispatcher.expected_message_id(), 4);
        assert!(dispatcher.is_empty());
    }

    #[test]
    fn missing_gap_callback_cannot_exceed_the_absolute_wire_byte_budget() {
        let mut dispatcher = CallbackDispatcher::new(1, limits(1, 8));
        dispatcher.offer(callback(2, b"later")).unwrap();

        let error = dispatcher.offer(callback(1, b"oversized!")).unwrap_err();
        assert_eq!(
            error.kind,
            CallbackDispatchErrorKind::WireByteBudgetExceeded {
                limit: 8,
                retained: 5,
                incoming: 10,
            }
        );
        assert_eq!(error.callback.envelope.message_id(), 1);
        assert_eq!(dispatcher.expected_message_id(), 1);
        assert_eq!(dispatcher.pending_len(), 1);
        assert_eq!(dispatcher.queued_wire_bytes(), 5);
    }

    #[test]
    fn wire_byte_budget_counts_only_storage_retained_after_decode() {
        let mut dispatcher = CallbackDispatcher::new(1, limits(8, 8));
        let mut decoded = callback(1, b"raw!!");
        decoded.decompressed_payload_bytes = 4;

        let result = dispatcher.offer(decoded).unwrap();
        assert_eq!(result.queued_wire_bytes, 5);
        assert_eq!(dispatcher.queued_wire_bytes(), 5);
        assert_eq!(dispatcher.pop_ready().unwrap().decompressed_payload_bytes, 4);
        assert_eq!(dispatcher.queued_wire_bytes(), 0);
    }

    #[test]
    fn graph_byte_budget_bounds_parsed_payloads_and_is_released_on_pop() {
        let callback = callback_with_graph(1, b"wire");
        let graph_bytes = callback.payload_graph.estimated_heap_bytes();
        assert!(graph_bytes > 0);

        let mut dispatch_limits = limits(4, 1024);
        dispatch_limits.max_queued_graph_bytes = graph_bytes;
        let mut dispatcher = CallbackDispatcher::new(1, dispatch_limits);

        let result = dispatcher.offer(callback).unwrap();
        assert_eq!(result.queued_graph_bytes, graph_bytes);
        assert_eq!(dispatcher.queued_graph_bytes(), graph_bytes);

        let popped = dispatcher.pop_ready().unwrap();
        assert_eq!(popped.payload_graph.estimated_heap_bytes(), graph_bytes);
        assert_eq!(dispatcher.queued_graph_bytes(), 0);
    }

    #[test]
    fn oversized_callback_graph_is_returned_without_entering_dispatch_queue() {
        let callback = callback_with_graph(1, b"wire");
        let graph_bytes = callback.payload_graph.estimated_heap_bytes();
        let mut dispatch_limits = limits(4, 1024);
        dispatch_limits.max_queued_graph_bytes = graph_bytes - 1;
        let mut dispatcher = CallbackDispatcher::new(1, dispatch_limits);

        let error = dispatcher.offer(callback).unwrap_err();
        assert_eq!(
            error.kind,
            CallbackDispatchErrorKind::GraphByteBudgetExceeded {
                limit: graph_bytes - 1,
                retained: 0,
                incoming: graph_bytes,
            }
        );
        assert!(!error.kind.is_recoverable_backpressure());
        assert_eq!(error.callback.envelope.message_id(), 1);
        assert_eq!(dispatcher.queued_graph_bytes(), 0);
        assert!(dispatcher.is_empty());
    }

    #[test]
    fn graph_memory_backpressure_can_be_retried_after_the_queue_drains() {
        let first = callback_with_graph(1, b"one");
        let graph_bytes = first.payload_graph.estimated_heap_bytes();
        let mut dispatch_limits = limits(4, 1024);
        dispatch_limits.max_queued_graph_bytes = graph_bytes;
        let mut dispatcher = CallbackDispatcher::new(1, dispatch_limits);
        dispatcher.offer(first).unwrap();

        let rejected = dispatcher
            .offer(callback_with_graph(2, b"two"))
            .unwrap_err();
        assert_eq!(
            rejected.kind,
            CallbackDispatchErrorKind::GraphByteBudgetExceeded {
                limit: graph_bytes,
                retained: graph_bytes,
                incoming: graph_bytes,
            }
        );
        assert!(rejected.kind.is_recoverable_backpressure());

        assert_eq!(dispatcher.pop_ready().unwrap().envelope.message_id(), 1);
        dispatcher.offer(*rejected.callback).unwrap();
        assert_eq!(dispatcher.queued_graph_bytes(), graph_bytes);
        assert_eq!(dispatcher.pop_ready().unwrap().envelope.message_id(), 2);
        assert_eq!(dispatcher.queued_graph_bytes(), 0);
    }

    #[test]
    fn graph_memory_budget_keeps_the_gap_filler_progress_exception() {
        let later = callback_with_graph(2, b"two");
        let graph_bytes = later.payload_graph.estimated_heap_bytes();
        let mut dispatch_limits = limits(4, 1024);
        dispatch_limits.max_queued_graph_bytes = graph_bytes;
        let mut dispatcher = CallbackDispatcher::new(1, dispatch_limits);
        dispatcher.offer(later).unwrap();

        let result = dispatcher.offer(callback_with_graph(1, b"one")).unwrap();
        assert_eq!(result.ready_callbacks, 2);
        assert_eq!(dispatcher.queued_graph_bytes(), graph_bytes * 2);
        assert_eq!(dispatcher.pop_ready().unwrap().envelope.message_id(), 1);
        assert_eq!(dispatcher.pop_ready().unwrap().envelope.message_id(), 2);
        assert_eq!(dispatcher.queued_graph_bytes(), 0);
    }

    #[test]
    fn duplicate_and_stale_callbacks_do_not_consume_queue_capacity() {
        let mut dispatcher = CallbackDispatcher::new(1, limits(1, 1024));
        dispatcher.offer(callback(2, b"later")).unwrap();

        assert_eq!(
            dispatcher
                .offer(callback(2, b"duplicate"))
                .unwrap()
                .disposition,
            CallbackDispatchDisposition::Duplicate
        );
        assert_eq!(dispatcher.queued_len(), 1);

        dispatcher.offer(callback(1, b"first")).unwrap();
        assert_eq!(dispatcher.queued_len(), 2);
        dispatcher.pop_ready();
        dispatcher.pop_ready();

        assert_eq!(
            dispatcher.offer(callback(1, b"stale")).unwrap().disposition,
            CallbackDispatchDisposition::Stale
        );
        assert_eq!(dispatcher.queued_len(), 0);
    }

    #[test]
    fn expired_gap_releases_waiting_callbacks_without_losing_order() {
        let mut dispatcher = CallbackDispatcher::new(1, limits(8, 1024));
        dispatcher.offer(callback(3, b"three")).unwrap();
        dispatcher.offer(callback(4, b"four")).unwrap();

        let gap = dispatcher.skip_expired_gap().unwrap();
        assert_eq!(
            gap.disposition,
            GapDisposition::Skipped {
                first_missing: 1,
                last_missing: 2,
            }
        );
        assert_eq!(gap.released, 2);
        assert_eq!(dispatcher.pop_ready().unwrap().envelope.message_id(), 3);
        assert_eq!(dispatcher.pop_ready().unwrap().envelope.message_id(), 4);
    }
}
