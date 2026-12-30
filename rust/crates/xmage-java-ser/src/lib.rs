//! Java Object Serialization v5 graph model and bounded stream reader/writer.
//!
//! This crate separates the lossless wire graph from XMage's DTO schema. The
//! graph uses arena indices rather than recursive reference-counted objects, so
//! shared references and cycles are representable without pointer churn. The
//! bounded reader and identity-aware writer preserve core serializable objects,
//! arrays, enum values, custom block data and Java reference handles. Stream
//! exceptions and legacy non-block Externalizable payloads remain unsupported.

#![forbid(unsafe_code)]

mod graph;
mod limits;
mod reader;
mod writer;

pub use graph::{
    ArrayElements, ClassData, ClassDescriptor, ClassField, ClassId, CustomData, FieldValue,
    GraphBuilder, GraphError, JavaString, NodeId, ObjectGraph, PrimitiveValue, ValueNode,
};
pub use limits::{DecodeBudget, DecodeError, DecodeLimits};
pub use reader::{
    DecodedPrefix, DecodedStream, JavaSerError, StreamItem, decode_objects, decode_prefix_items,
    decode_stream,
};
pub use writer::{encode_objects, encode_stream};

pub const STREAM_MAGIC: u16 = 0xaced;
pub const STREAM_VERSION: u16 = 5;
