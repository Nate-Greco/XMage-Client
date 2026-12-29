//! UI-independent XMage client core.
//!
//! The core owns protocol decoding, session lifecycle and typed application
//! events. SwiftUI must not depend on JBoss, Java serialization or upstream DTO
//! class names.

pub mod callback;

pub use callback::CallbackEnvelope;
pub use xmage_protocol::{
    CallbackCategory, CallbackMethod, CallbackOrigin,
};
