//! Java Object Serialization v5 writer over the lossless object graph.
//!
//! Handles are assigned in wire order and tracked by graph identity. This keeps
//! cycles and shared references intact without cloning object subgraphs.

use std::collections::HashMap;

use crate::graph::{
    ArrayElements, ClassData, ClassField, ClassId, CustomData, FieldValue, JavaString, NodeId,
    ObjectGraph, PrimitiveValue, ValueNode,
};
use crate::limits::{DecodeBudget, DecodeLimits};
use crate::{JavaSerError, StreamItem};

const BASE_WIRE_HANDLE: u32 = 0x007e_0000;

const TC_NULL: u8 = 0x70;
const TC_REFERENCE: u8 = 0x71;
const TC_CLASSDESC: u8 = 0x72;
const TC_OBJECT: u8 = 0x73;
const TC_STRING: u8 = 0x74;
const TC_ARRAY: u8 = 0x75;
const TC_CLASS: u8 = 0x76;
const TC_BLOCKDATA: u8 = 0x77;
const TC_ENDBLOCKDATA: u8 = 0x78;
const TC_RESET: u8 = 0x79;
const TC_BLOCKDATALONG: u8 = 0x7a;
const TC_LONGSTRING: u8 = 0x7c;
const TC_PROXYCLASSDESC: u8 = 0x7d;
const TC_ENUM: u8 = 0x7e;

const SC_WRITE_METHOD: u8 = 0x01;
const SC_SERIALIZABLE: u8 = 0x02;
const SC_EXTERNALIZABLE: u8 = 0x04;
const SC_BLOCK_DATA: u8 = 0x08;

/// Encode the graph's roots as a complete Java ObjectOutputStream.
pub fn encode_objects(graph: &ObjectGraph, limits: DecodeLimits) -> Result<Vec<u8>, JavaSerError> {
    let mut state = WriterState::new(limits);
    state.write_u16(crate::STREAM_MAGIC)?;
    state.write_u16(crate::STREAM_VERSION)?;

    state.budget.charge_collection(graph.roots().len())?;
    for root in graph.roots() {
        write_node(&mut state, graph, *root, 0)?;
    }

    Ok(state.output)
}

/// Encode stream items, including top-level block data and reset records.
pub fn encode_stream(
    graph: &ObjectGraph,
    items: &[StreamItem],
    limits: DecodeLimits,
) -> Result<Vec<u8>, JavaSerError> {
    let mut state = WriterState::new(limits);
    state.write_u16(crate::STREAM_MAGIC)?;
    state.write_u16(crate::STREAM_VERSION)?;

    state.budget.charge_collection(items.len())?;
    for item in items {
        match item {
            StreamItem::BlockData(bytes) => write_block_data(&mut state, bytes)?,
            StreamItem::Object(id) => write_node(&mut state, graph, *id, 0)?,
            StreamItem::Null => state.write_u8(TC_NULL)?,
            StreamItem::Reset => {
                state.write_u8(TC_RESET)?;
                state.reset_handles();
            }
        }
    }

    Ok(state.output)
}

struct WriterState {
    output: Vec<u8>,
    budget: DecodeBudget,
    next_handle: u32,
    node_handles: HashMap<NodeId, u32>,
    class_handles: HashMap<ClassId, u32>,
    metadata_string_handles: HashMap<JavaString, u32>,
}

impl WriterState {
    fn new(limits: DecodeLimits) -> Self {
        Self {
            output: Vec::new(),
            budget: DecodeBudget::new(limits),
            next_handle: BASE_WIRE_HANDLE,
            node_handles: HashMap::new(),
            class_handles: HashMap::new(),
            metadata_string_handles: HashMap::new(),
        }
    }

    fn append(&mut self, bytes: &[u8]) -> Result<(), JavaSerError> {
        let actual = self
            .output
            .len()
            .checked_add(bytes.len())
            .ok_or(JavaSerError::InvalidLength(i64::MAX))?;
        self.budget.check_message_bytes(actual)?;
        self.output.extend_from_slice(bytes);
        Ok(())
    }

    fn write_u8(&mut self, value: u8) -> Result<(), JavaSerError> {
        self.append(&[value])
    }

    fn write_u16(&mut self, value: u16) -> Result<(), JavaSerError> {
        self.append(&value.to_be_bytes())
    }

    fn write_i32(&mut self, value: i32) -> Result<(), JavaSerError> {
        self.append(&value.to_be_bytes())
    }

    fn write_u32(&mut self, value: u32) -> Result<(), JavaSerError> {
        self.append(&value.to_be_bytes())
    }

    fn write_i64(&mut self, value: i64) -> Result<(), JavaSerError> {
        self.append(&value.to_be_bytes())
    }

    fn assign_handle(&mut self) -> Result<u32, JavaSerError> {
        self.budget.charge_handle()?;
        let handle = self.next_handle;
        self.next_handle = self
            .next_handle
            .checked_add(1)
            .ok_or(JavaSerError::InvalidLength(i64::MAX))?;
        Ok(handle)
    }

    fn reset_handles(&mut self) {
        self.next_handle = BASE_WIRE_HANDLE;
        self.node_handles.clear();
        self.class_handles.clear();
        self.metadata_string_handles.clear();
    }

    fn write_reference(&mut self, handle: u32) -> Result<(), JavaSerError> {
        self.write_u8(TC_REFERENCE)?;
        self.write_u32(handle)
    }

    fn write_utf_string(&mut self, value: &str) -> Result<(), JavaSerError> {
        let byte_len = modified_utf8_len(value.encode_utf16())?;
        self.budget.charge_string_bytes(value.len())?;
        self.write_utf_bytes(value, byte_len)
    }

    fn write_utf_field_name(&mut self, value: &str) -> Result<(), JavaSerError> {
        let byte_len = modified_utf8_len(value.encode_utf16())?;
        self.budget.charge_field_name_bytes(value.len())?;
        self.write_utf_bytes(value, byte_len)
    }

    fn write_utf_bytes(&mut self, value: &str, byte_len: usize) -> Result<(), JavaSerError> {
        // Count first for Java's required length prefix, then encode directly
        // into the final output Vec instead of allocating a byte buffer.
        let length =
            u16::try_from(byte_len).map_err(|_| JavaSerError::InvalidLength(byte_len as i64))?;
        self.write_u16(length)?;
        self.append_modified_utf8(value.encode_utf16(), byte_len)
    }

    fn write_new_string_units(
        &mut self,
        units: &[u16],
        byte_len: usize,
    ) -> Result<(), JavaSerError> {
        if byte_len <= u16::MAX as usize {
            self.write_u8(TC_STRING)?;
            self.write_u16(byte_len as u16)?;
        } else {
            self.write_u8(TC_LONGSTRING)?;
            let length =
                u64::try_from(byte_len).map_err(|_| JavaSerError::InvalidLength(i64::MAX))?;
            self.append(&length.to_be_bytes())?;
        }
        self.append_modified_utf8(units.iter().copied(), byte_len)
    }

    fn append_modified_utf8(
        &mut self,
        units: impl Iterator<Item = u16>,
        byte_len: usize,
    ) -> Result<(), JavaSerError> {
        let actual = self
            .output
            .len()
            .checked_add(byte_len)
            .ok_or(JavaSerError::InvalidLength(i64::MAX))?;
        self.budget.check_message_bytes(actual)?;
        self.output.reserve(byte_len);

        for unit in units {
            match unit {
                0 => self.output.extend_from_slice(&[0xc0, 0x80]),
                0x0001..=0x007f => self.output.push(unit as u8),
                0x0080..=0x07ff => {
                    self.output.push(0xc0 | (unit >> 6) as u8);
                    self.output.push(0x80 | (unit & 0x3f) as u8);
                }
                _ => {
                    self.output.push(0xe0 | (unit >> 12) as u8);
                    self.output.push(0x80 | ((unit >> 6) & 0x3f) as u8);
                    self.output.push(0x80 | (unit & 0x3f) as u8);
                }
            }
        }
        Ok(())
    }

    fn write_java_string_node(
        &mut self,
        id: NodeId,
        value: &JavaString,
    ) -> Result<(), JavaSerError> {
        let units = value.as_utf16_units();
        let byte_len = modified_utf8_len(units.iter().copied())?;
        self.budget.charge_string_bytes(byte_len)?;
        self.budget.charge_node()?;
        self.write_new_string_units(units, byte_len)?;
        let handle = self.assign_handle()?;
        self.node_handles.insert(id, handle);
        Ok(())
    }

    fn write_metadata_string(&mut self, value: &str) -> Result<(), JavaSerError> {
        // JavaString itself is the UTF-16 handle key, so it can be moved into
        // the lookup map after writing instead of cloning its code-unit Vec.
        let key = JavaString::from(value);
        if let Some(handle) = self.metadata_string_handles.get(&key).copied() {
            return self.write_reference(handle);
        }

        let byte_len = modified_utf8_len(key.as_utf16_units().iter().copied())?;
        self.budget.charge_string_bytes(byte_len)?;
        self.budget.charge_node()?;
        self.write_new_string_units(key.as_utf16_units(), byte_len)?;
        let handle = self.assign_handle()?;
        self.metadata_string_handles.insert(key, handle);
        Ok(())
    }

    fn write_metadata_java_string(&mut self, value: &JavaString) -> Result<(), JavaSerError> {
        // Borrow the UTF-16 units for the common repeated-string case. Clone
        // the key only when a new stream handle actually needs to be stored.
        if let Some(handle) = self
            .metadata_string_handles
            .get(value.as_utf16_units())
            .copied()
        {
            return self.write_reference(handle);
        }
        let key = value.clone();

        let byte_len = modified_utf8_len(value.as_utf16_units().iter().copied())?;
        self.budget.charge_string_bytes(byte_len)?;
        self.budget.charge_node()?;
        self.write_new_string_units(value.as_utf16_units(), byte_len)?;
        let handle = self.assign_handle()?;
        self.metadata_string_handles.insert(key, handle);
        Ok(())
    }
}

/// Count bytes in Java modified UTF-8 without materializing the encoding.
/// NUL is two bytes (C0 80); supplementary Unicode characters are already
/// represented as two UTF-16 surrogate units and therefore use six bytes.
fn modified_utf8_len(mut units: impl Iterator<Item = u16>) -> Result<usize, JavaSerError> {
    units.try_fold(0usize, |length, unit| {
        let width = match unit {
            0 => 2,
            0x0001..=0x007f => 1,
            0x0080..=0x07ff => 2,
            _ => 3,
        };
        length
            .checked_add(width)
            .ok_or(JavaSerError::InvalidLength(i64::MAX))
    })
}

fn write_block_data(state: &mut WriterState, bytes: &[u8]) -> Result<(), JavaSerError> {
    if bytes.len() <= u8::MAX as usize {
        state.write_u8(TC_BLOCKDATA)?;
        state.write_u8(bytes.len() as u8)?;
    } else {
        let length = i32::try_from(bytes.len())
            .map_err(|_| JavaSerError::InvalidLength(bytes.len() as i64))?;
        state.write_u8(TC_BLOCKDATALONG)?;
        state.write_i32(length)?;
    }
    state.append(bytes)
}

fn write_custom_data(
    state: &mut WriterState,
    graph: &ObjectGraph,
    items: &[CustomData],
    depth: usize,
) -> Result<(), JavaSerError> {
    state.budget.charge_collection(items.len())?;
    for item in items {
        match item {
            CustomData::Block(bytes) => write_block_data(state, bytes)?,
            CustomData::Value(id) => write_node(state, graph, *id, depth + 1)?,
            CustomData::Null => state.write_u8(TC_NULL)?,
        }
    }
    Ok(())
}

fn write_annotations(
    state: &mut WriterState,
    graph: &ObjectGraph,
    annotations: &[CustomData],
    depth: usize,
) -> Result<(), JavaSerError> {
    write_custom_data(state, graph, annotations, depth)?;
    state.write_u8(TC_ENDBLOCKDATA)
}

fn write_class_descriptor(
    state: &mut WriterState,
    graph: &ObjectGraph,
    id: ClassId,
    depth: usize,
) -> Result<(), JavaSerError> {
    state.budget.check_depth(depth)?;
    if let Some(handle) = state.class_handles.get(&id).copied() {
        return state.write_reference(handle);
    }

    let descriptor = graph
        .class(id)
        .ok_or(JavaSerError::Graph(crate::GraphError::InvalidClassId(id)))?;
    let is_proxy =
        descriptor.name == "<java-proxy-class>" || !descriptor.proxy_interfaces.is_empty();

    if is_proxy {
        state.write_u8(TC_PROXYCLASSDESC)?;
        let handle = state.assign_handle()?;
        state.class_handles.insert(id, handle);

        let count = i32::try_from(descriptor.proxy_interfaces.len())
            .map_err(|_| JavaSerError::InvalidLength(descriptor.proxy_interfaces.len() as i64))?;
        state
            .budget
            .charge_collection(descriptor.proxy_interfaces.len())?;
        state.write_i32(count)?;
        for interface in &descriptor.proxy_interfaces {
            state.write_utf_string(interface)?;
        }
    } else {
        state.write_u8(TC_CLASSDESC)?;
        state.write_utf_string(&descriptor.name)?;
        state.write_i64(descriptor.serial_version_uid)?;
        let handle = state.assign_handle()?;
        state.class_handles.insert(id, handle);

        let field_count = u16::try_from(descriptor.fields.len())
            .map_err(|_| JavaSerError::InvalidLength(descriptor.fields.len() as i64))?;
        state.budget.charge_collection(descriptor.fields.len())?;
        state.write_u8(descriptor.flags)?;
        state.write_u16(field_count)?;

        for field in &descriptor.fields {
            write_class_field(state, field)?;
        }
    }

    write_annotations(state, graph, &descriptor.annotations, depth + 1)?;
    if let Some(parent) = descriptor.superclass {
        write_class_descriptor(state, graph, parent, depth + 1)?;
    } else {
        state.write_u8(TC_NULL)?;
    }
    Ok(())
}

fn write_class_field(state: &mut WriterState, field: &ClassField) -> Result<(), JavaSerError> {
    state.write_u8(field.type_code)?;
    state.write_utf_field_name(&field.name)?;
    match (field.type_code, field.signature.as_deref()) {
        (b'L' | b'[', Some(signature)) => state.write_metadata_string(signature),
        (b'L' | b'[', None) => Err(JavaSerError::InvalidToken(field.type_code)),
        (_, None) => Ok(()),
        (_, Some(_)) => Err(JavaSerError::InvalidToken(field.type_code)),
    }
}

fn write_node(
    state: &mut WriterState,
    graph: &ObjectGraph,
    id: NodeId,
    depth: usize,
) -> Result<(), JavaSerError> {
    state.budget.check_depth(depth)?;
    if let Some(handle) = state.node_handles.get(&id).copied() {
        return state.write_reference(handle);
    }

    let node = graph
        .node(id)
        .ok_or(JavaSerError::Graph(crate::GraphError::InvalidNodeId(id)))?;

    match node {
        ValueNode::String(value) => state.write_java_string_node(id, value),
        ValueNode::Object { class_data } => {
            let class = class_data
                .last()
                .ok_or(JavaSerError::MissingClassDescriptor)?
                .class;
            state.write_u8(TC_OBJECT)?;
            write_class_descriptor(state, graph, class, depth + 1)?;
            let handle = state.assign_handle()?;
            state.node_handles.insert(id, handle);
            write_object_data(state, graph, class_data, depth + 1)
        }
        ValueNode::Array { class, elements } => {
            state.write_u8(TC_ARRAY)?;
            write_class_descriptor(state, graph, *class, depth + 1)?;
            let handle = state.assign_handle()?;
            state.node_handles.insert(id, handle);
            write_array_elements(state, graph, *class, elements, depth + 1)
        }
        ValueNode::Class(class) => {
            state.write_u8(TC_CLASS)?;
            write_class_descriptor(state, graph, *class, depth + 1)?;
            let handle = state.assign_handle()?;
            state.node_handles.insert(id, handle);
            Ok(())
        }
        ValueNode::Enum { class, constant } => {
            state.write_u8(TC_ENUM)?;
            write_class_descriptor(state, graph, *class, depth + 1)?;
            let handle = state.assign_handle()?;
            state.node_handles.insert(id, handle);
            state.write_metadata_java_string(constant)
        }
    }
}

fn write_object_data(
    state: &mut WriterState,
    graph: &ObjectGraph,
    class_data: &[ClassData],
    depth: usize,
) -> Result<(), JavaSerError> {
    for data in class_data {
        let descriptor = graph.class(data.class).ok_or(JavaSerError::Graph(
            crate::GraphError::InvalidClassId(data.class),
        ))?;

        if descriptor.flags & SC_EXTERNALIZABLE != 0 {
            if descriptor.flags & SC_BLOCK_DATA == 0 {
                return Err(JavaSerError::UnsupportedLegacyExternalizable);
            }
            write_custom_data(state, graph, &data.custom_data, depth + 1)?;
            state.write_u8(TC_ENDBLOCKDATA)?;
            continue;
        }

        if descriptor.flags & SC_SERIALIZABLE != 0 {
            if data.fields.len() != descriptor.fields.len() {
                return Err(JavaSerError::MissingClassDescriptor);
            }
            state.budget.charge_collection(data.fields.len())?;
            for (field, value) in descriptor.fields.iter().zip(&data.fields) {
                write_field_value(state, graph, field.type_code, value, depth + 1)?;
            }
            if descriptor.flags & SC_WRITE_METHOD != 0 {
                write_custom_data(state, graph, &data.custom_data, depth + 1)?;
                state.write_u8(TC_ENDBLOCKDATA)?;
            } else if !data.custom_data.is_empty() {
                return Err(JavaSerError::UnsupportedClassFlags(descriptor.flags));
            }
            continue;
        }

        if !data.fields.is_empty() || !data.custom_data.is_empty() {
            return Err(JavaSerError::UnsupportedClassFlags(descriptor.flags));
        }
    }
    Ok(())
}

fn write_field_value(
    state: &mut WriterState,
    graph: &ObjectGraph,
    type_code: u8,
    value: &FieldValue,
    depth: usize,
) -> Result<(), JavaSerError> {
    match (type_code, value) {
        (b'B', FieldValue::Primitive(PrimitiveValue::Byte(value))) => state.write_u8(*value as u8),
        (b'C', FieldValue::Primitive(PrimitiveValue::Char(value))) => state.write_u16(*value),
        (b'D', FieldValue::Primitive(PrimitiveValue::Double(value))) => {
            state.append(&value.to_bits().to_be_bytes())
        }
        (b'F', FieldValue::Primitive(PrimitiveValue::Float(value))) => {
            state.append(&value.to_bits().to_be_bytes())
        }
        (b'I', FieldValue::Primitive(PrimitiveValue::Int(value))) => state.write_i32(*value),
        (b'J', FieldValue::Primitive(PrimitiveValue::Long(value))) => state.write_i64(*value),
        (b'S', FieldValue::Primitive(PrimitiveValue::Short(value))) => {
            state.append(&value.to_be_bytes())
        }
        (b'Z', FieldValue::Primitive(PrimitiveValue::Boolean(value))) => {
            state.write_u8(u8::from(*value))
        }
        (b'L' | b'[', FieldValue::Reference(Some(id))) => write_node(state, graph, *id, depth + 1),
        (b'L' | b'[', FieldValue::Reference(None)) => state.write_u8(TC_NULL),
        _ => Err(JavaSerError::InvalidToken(type_code)),
    }
}

fn write_array_elements(
    state: &mut WriterState,
    graph: &ObjectGraph,
    class: ClassId,
    elements: &ArrayElements,
    depth: usize,
) -> Result<(), JavaSerError> {
    let descriptor =
        graph
            .class(class)
            .ok_or(JavaSerError::Graph(crate::GraphError::InvalidClassId(
                class,
            )))?;
    let component = descriptor.name.as_bytes().get(1).copied();
    let length = match elements {
        ArrayElements::Primitive(values) => values.len(),
        ArrayElements::References(values) => values.len(),
    };
    let wire_length =
        i32::try_from(length).map_err(|_| JavaSerError::InvalidLength(length as i64))?;
    state.budget.charge_collection(length)?;
    state.write_i32(wire_length)?;

    match (component, elements) {
        (
            Some(code @ (b'Z' | b'B' | b'C' | b'S' | b'I' | b'J' | b'F' | b'D')),
            ArrayElements::Primitive(values),
        ) => {
            for value in values {
                write_primitive(state, code, value)?;
            }
        }
        (Some(b'L' | b'['), ArrayElements::References(values)) => {
            for value in values {
                match value {
                    Some(id) => write_node(state, graph, *id, depth + 1)?,
                    None => state.write_u8(TC_NULL)?,
                }
            }
        }
        _ => return Err(JavaSerError::UnsupportedClassFlags(descriptor.flags)),
    }
    Ok(())
}

fn write_primitive(
    state: &mut WriterState,
    type_code: u8,
    value: &PrimitiveValue,
) -> Result<(), JavaSerError> {
    match (type_code, value) {
        (b'Z', PrimitiveValue::Boolean(value)) => state.write_u8(u8::from(*value)),
        (b'B', PrimitiveValue::Byte(value)) => state.write_u8(*value as u8),
        (b'C', PrimitiveValue::Char(value)) => state.write_u16(*value),
        (b'S', PrimitiveValue::Short(value)) => state.append(&value.to_be_bytes()),
        (b'I', PrimitiveValue::Int(value)) => state.write_i32(*value),
        (b'J', PrimitiveValue::Long(value)) => state.write_i64(*value),
        (b'F', PrimitiveValue::Float(value)) => state.append(&value.to_bits().to_be_bytes()),
        (b'D', PrimitiveValue::Double(value)) => state.append(&value.to_bits().to_be_bytes()),
        _ => Err(JavaSerError::InvalidToken(type_code)),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::graph::{ClassDescriptor, GraphBuilder};

    fn descriptor(name: &str, fields: &[ClassField], flags: u8) -> ClassDescriptor {
        ClassDescriptor {
            name: name.into(),
            serial_version_uid: 1,
            flags,
            fields: fields.to_vec(),
            proxy_interfaces: Vec::new(),
            annotations: Vec::new(),
            superclass: None,
        }
    }

    fn round_trip(graph: &ObjectGraph) -> ObjectGraph {
        let bytes = encode_objects(graph, DecodeLimits::default()).unwrap();
        crate::decode_objects(&bytes, DecodeLimits::default()).unwrap()
    }

    fn empty_serializable_object(class_name: &str) -> ObjectGraph {
        let mut builder = GraphBuilder::new();
        let class = builder
            .add_class(descriptor(class_name, &[], SC_SERIALIZABLE))
            .unwrap();
        let node = builder.reserve_node().unwrap();
        builder
            .define_node(
                node,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class,
                        fields: Vec::new(),
                        custom_data: Vec::new(),
                    }],
                },
            )
            .unwrap();
        builder.add_root(node).unwrap();
        builder.finish().unwrap()
    }

    #[test]
    fn class_names_use_the_general_string_budget() {
        let graph = empty_serializable_object("example.ClassName");
        let limits = DecodeLimits {
            max_total_string_bytes: 4,
            ..DecodeLimits::default()
        };

        assert!(matches!(
            encode_objects(&graph, limits),
            Err(JavaSerError::Budget(_))
        ));
    }

    #[test]
    fn class_name_budget_matches_decoded_utf8_length_for_supplementary_characters() {
        let graph = empty_serializable_object("example.🧙");
        let limits = DecodeLimits {
            max_total_string_bytes: "example.🧙".len(),
            ..DecodeLimits::default()
        };

        let bytes = encode_objects(&graph, limits).unwrap();
        assert!(crate::decode_objects(&bytes, limits).is_ok());
    }

    #[test]
    fn field_name_budget_matches_decoded_utf8_length() {
        let mut builder = GraphBuilder::new();
        let class = builder
            .add_class(descriptor(
                "A",
                &[ClassField {
                    name: "🧙".into(),
                    type_code: b'I',
                    signature: None,
                }],
                SC_SERIALIZABLE,
            ))
            .unwrap();
        let node = builder.reserve_node().unwrap();
        builder
            .define_node(
                node,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class,
                        fields: vec![FieldValue::Primitive(PrimitiveValue::Int(1))],
                        custom_data: Vec::new(),
                    }],
                },
            )
            .unwrap();
        builder.add_root(node).unwrap();
        let graph = builder.finish().unwrap();
        let limits = DecodeLimits {
            max_total_string_bytes: 1,
            max_total_field_name_bytes: "🧙".len(),
            ..DecodeLimits::default()
        };

        let bytes = encode_objects(&graph, limits).unwrap();
        assert!(crate::decode_objects(&bytes, limits).is_ok());
    }

    #[test]
    fn class_names_do_not_consume_the_field_name_budget() {
        let graph = empty_serializable_object("example.ClassName");
        let limits = DecodeLimits {
            max_total_field_name_bytes: 0,
            ..DecodeLimits::default()
        };

        let bytes = encode_objects(&graph, limits).unwrap();
        let decoded = crate::decode_objects(&bytes, limits).unwrap();
        assert_eq!(decoded.class(ClassId(0)).unwrap().name, "example.ClassName");
    }

    #[test]
    fn top_level_stream_items_obey_the_same_collection_budget_as_the_reader() {
        let mut builder = GraphBuilder::new();
        for value in ["first", "second"] {
            let node = builder.reserve_node().unwrap();
            builder
                .define_node(node, ValueNode::String(value.into()))
                .unwrap();
            builder.add_root(node).unwrap();
        }
        let graph = builder.finish().unwrap();
        let limits = DecodeLimits {
            max_collection_elements: 1,
            ..DecodeLimits::default()
        };

        assert!(matches!(
            encode_objects(&graph, limits),
            Err(JavaSerError::Budget(_))
        ));
        assert!(matches!(
            encode_stream(&ObjectGraph::default(), &[StreamItem::Null, StreamItem::Null], limits),
            Err(JavaSerError::Budget(_))
        ));
    }

    #[test]
    fn modified_utf8_length_matches_null_and_multibyte_encoding() {
        let text = "plain ascii \0 café 漢字 🧙";
        let units: Vec<_> = text.encode_utf16().collect();
        let expected = units
            .iter()
            .map(|unit| match unit {
                0 => 2,
                1..=0x7f => 1,
                0x80..=0x7ff => 2,
                _ => 3,
            })
            .sum::<usize>();
        assert_eq!(modified_utf8_len(text.encode_utf16()).unwrap(), expected);
    }

    #[test]
    fn round_trips_java_string_with_modified_utf8_and_unpaired_surrogate() {
        let mut builder = GraphBuilder::new();
        let id = builder.reserve_node().unwrap();
        builder
            .define_node(
                id,
                ValueNode::String(JavaString::from_utf16_units(vec![
                    0, 0xd800, 0x1f60, 0xde00,
                ])),
            )
            .unwrap();
        builder.add_root(id).unwrap();

        let graph = builder.finish().unwrap();
        let decoded = round_trip(&graph);
        let Some(ValueNode::String(value)) = decoded.node(id) else {
            panic!("expected string");
        };
        assert_eq!(value.as_utf16_units(), &[0, 0xd800, 0x1f60, 0xde00]);
    }

    #[test]
    fn round_trips_serializable_object_with_primitive_fields() {
        let mut builder = GraphBuilder::new();
        let class = builder
            .add_class(descriptor(
                "example.Counter",
                &[ClassField {
                    name: "count".into(),
                    type_code: b'I',
                    signature: None,
                }],
                SC_SERIALIZABLE,
            ))
            .unwrap();
        let node = builder.reserve_node().unwrap();
        builder
            .define_node(
                node,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class,
                        fields: vec![FieldValue::Primitive(PrimitiveValue::Int(42))],
                        custom_data: Vec::new(),
                    }],
                },
            )
            .unwrap();
        builder.add_root(node).unwrap();

        let decoded = round_trip(&builder.finish().unwrap());
        let root = decoded.roots()[0];
        let Some(ValueNode::Object { class_data }) = decoded.node(root) else {
            panic!("expected object");
        };
        assert_eq!(
            class_data[0].fields,
            [FieldValue::Primitive(PrimitiveValue::Int(42))]
        );
    }

    #[test]
    fn round_trips_self_references_and_shared_object_identity() {
        let mut builder = GraphBuilder::new();
        let class = builder
            .add_class(descriptor(
                "example.Node",
                &[ClassField {
                    name: "next".into(),
                    type_code: b'L',
                    signature: Some("Ljava/lang/Object;".into()),
                }],
                SC_SERIALIZABLE,
            ))
            .unwrap();
        let node = builder.reserve_node().unwrap();
        builder
            .define_node(
                node,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class,
                        fields: vec![FieldValue::Reference(Some(node))],
                        custom_data: Vec::new(),
                    }],
                },
            )
            .unwrap();
        builder.add_root(node).unwrap();

        let decoded = round_trip(&builder.finish().unwrap());
        let root = decoded.roots()[0];
        let Some(ValueNode::Object { class_data }) = decoded.node(root) else {
            panic!("expected object");
        };
        assert_eq!(class_data[0].fields, [FieldValue::Reference(Some(root))]);
    }

    #[test]
    fn custom_data_annotations_obey_the_output_collection_budget() {
        let mut builder = GraphBuilder::new();
        let class = builder
            .add_class(descriptor(
                "example.Annotated",
                &[],
                SC_SERIALIZABLE | SC_WRITE_METHOD,
            ))
            .unwrap();
        let node = builder.reserve_node().unwrap();
        builder
            .define_node(
                node,
                ValueNode::Object {
                    class_data: vec![crate::graph::ClassData {
                        class,
                        fields: Vec::new(),
                        custom_data: vec![CustomData::Block(Vec::new()); 3],
                    }],
                },
            )
            .unwrap();
        builder.add_root(node).unwrap();
        let graph = builder.finish().unwrap();
        let limits = DecodeLimits {
            max_collection_elements: 2,
            ..DecodeLimits::default()
        };

        assert!(matches!(
            encode_objects(&graph, limits),
            Err(JavaSerError::Budget(_))
        ));
    }

    #[test]
    fn refuses_a_graph_that_exceeds_the_output_budget() {
        let mut builder = GraphBuilder::new();
        let id = builder.reserve_node().unwrap();
        builder
            .define_node(id, ValueNode::String("too large".into()))
            .unwrap();
        builder.add_root(id).unwrap();

        let graph = builder.finish().unwrap();
        let limits = DecodeLimits {
            max_message_bytes: 8,
            ..DecodeLimits::default()
        };
        assert!(matches!(
            encode_objects(&graph, limits),
            Err(JavaSerError::Budget(_))
        ));
    }

    #[test]
    fn rejects_an_object_graph_with_missing_class_data() {
        let mut builder = GraphBuilder::new();
        builder
            .add_class(descriptor("example.Empty", &[], SC_SERIALIZABLE))
            .unwrap();
        let id = builder.reserve_node().unwrap();
        builder
            .define_node(id, ValueNode::Object { class_data: vec![] })
            .unwrap();
        builder.add_root(id).unwrap();

        let graph = builder.finish().unwrap();
        assert_eq!(
            encode_objects(&graph, DecodeLimits::default()),
            Err(JavaSerError::MissingClassDescriptor)
        );
    }
}
