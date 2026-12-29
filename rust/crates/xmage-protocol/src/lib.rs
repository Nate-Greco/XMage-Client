//! Version-pinned XMage protocol metadata.
 //!
 //! Generated DTOs will live beside the hand-maintained protocol contracts. The
 //! callback catalog is checked against the upstream Java enum in tests.
 
 pub mod callback;
 
 pub use callback::{
     CallbackCategory, CallbackMethod, CallbackOrigin, CALLBACK_METHOD_COUNT,
     SERVER_CALLBACK_COUNT,
 };
