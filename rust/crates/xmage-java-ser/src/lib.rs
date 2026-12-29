//! Java Object Serialization v5 model and bounded decoder limits.
//!
//! This crate deliberately separates the lossless wire graph from XMage's DTO
//! schema. The graph uses arena indices rather than recursive reference-counted
//! objects, so shared references and cycles are representable without pointer
//! churn. The byte codec is the next implementation slice; this module defines
//! its stable in-memory contract and resource accounting.

#![forbid(unsafe_code)]

mod graph;
mod limits;

pub use graph::{
    ArrayElements, ClassDescriptor, ClassField, ClassId, ClassData, CustomData,
    FieldValue, GraphBuilder, GraphError, NodeId, ObjectGraph, ValueNode,
};
pub use limits::{DecodeBudget, DecodeError, DecodeLimits};

pub const STREAM_MAGIC: u16 = 0xaced;
pub const STREAM_VERSION: u16 = 5;
