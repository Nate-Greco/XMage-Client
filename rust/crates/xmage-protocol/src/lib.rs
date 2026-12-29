//! Version-pinned XMage protocol metadata.
//!
//! Generated DTOs will live beside the hand-maintained protocol contracts. The
//! callback catalog is checked against the upstream Java enum in tests.

pub mod callback;

pub use callback::{
    CALLBACK_METHOD_COUNT, CallbackCategory, CallbackMethod, CallbackOrigin, SERVER_CALLBACK_COUNT,
};
