//! JBoss Remoting 2 wire envelope primitives for XMage.
//!
//! This crate intentionally does not own XMage callback or game DTO semantics.
//! The initial slice decodes a complete version-prefixed Java object stream and
//! exposes the byte-level prefix markers used by the stock client. Persistent
//! TCP connection handling, request DTO encoding, callback sockets and leases
//! are separate follow-on work.

#![forbid(unsafe_code)]

pub mod frame;

pub use frame::{
    decode_remoting_stream, message_prefix, closing_block, DecodedFrame, FrameError,
    LEGACY_VERSIONS, REMOTING_VERSION_2_2, REMOTING_CLOSING,
};
