//! JBoss Remoting 2 wire and socket primitives for XMage.
//!
//! This crate deliberately does not own XMage callback DTO or game-state
//! semantics. It implements versioned object-stream framing, a persistent
//! primary TCP connection, the raw Bisocket control socket, identified callback
//! sockets and callback transport acknowledgements. RPC invocation/session
//! setup, connection pooling, leases and reconnect remain higher-layer work.
//!
//! This is a transport foundation, not evidence of full live-server
//! interoperability; the pinned XMage integration suite is still outstanding.

#![forbid(unsafe_code)]

pub mod bisocket;
pub mod connection;
pub mod frame;
pub mod wire;

pub use bisocket::{BisocketCommand, BisocketControl, BisocketError, CallbackSocket, action_frame};
pub use connection::{ConnectionError, RemotingConnection};
pub use frame::{
    CallbackRecord, DecodedFrame, FrameError, LEGACY_VERSIONS, REMOTING_CLOSING,
    REMOTING_VERSION_2_2, RemotingRecord, closing_block, decode_next_callback_record,
    decode_next_remoting_record, decode_remoting_stream, message_prefix,
};
pub use wire::{
    InternalInvocationView, InvocationBuilder, InvocationRequestView, InvocationResponseView,
    InvokerLocatorView, NameBasedInvocationView, RemotingMessage, RpcArgument, WireError,
    decode_internal_invocation, decode_invocation_request, decode_invocation_response,
    decode_invoker_locator, decode_name_based_invocation,
};
