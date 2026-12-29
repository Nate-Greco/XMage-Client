//! Version-pinned XMage protocol metadata.
//!
//! Generated DTOs will live beside the hand-maintained protocol contracts. The
//! callback catalog is checked against the upstream Java enum in tests.

pub mod callback;
pub mod codegen;
pub mod schema;

pub use callback::{
    CALLBACK_METHOD_COUNT, CallbackCategory, CallbackMethod, CallbackOrigin, SERVER_CALLBACK_COUNT,
};

pub use schema::{
    CallbackMethodSchema, EXPECTED_MAGE_VERSION, EXPECTED_SCHEMA_VERSION, JavaClassSchema,
    JavaFieldSchema, MageServerMethodSchema, MageServerParameterSchema, SchemaError, WireSchema,
};
