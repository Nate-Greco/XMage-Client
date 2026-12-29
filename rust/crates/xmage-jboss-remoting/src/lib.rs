//! JBoss Remoting 2 wire envelope primitives for XMage.
//!
//! This crate intentionally does not own XMage callback or game DTO semantics.
//! The initial slice decodes a complete version-prefixed Java object stream and
//! exposes the byte-level prefix markers used by the stock client. Persistent
//! TCP connection handling, request DTO encoding, callback sockets and leases
//! are separate follow-on work.

#![forbid(unsafe_code)]

pub mod bisocket;
pub mod connection;
pub mod frame;

pub use bisocket::{BisocketCommand, BisocketControl, BisocketError, CallbackSocket, action_frame};
pub use connection::{ConnectionError, RemotingConnection};
pub use frame::{
    CallbackRecord, DecodedFrame, FrameError, LEGACY_VERSIONS, REMOTING_CLOSING,
    REMOTING_VERSION_2_2, RemotingRecord, closing_block, decode_next_callback_record,
    decode_next_remoting_record, decode_remoting_stream, message_prefix,
};
