//! Bounded reader for Java Object Serialization protocol version 5.
//!
//! The reader operates on a bounded slice or a prefix of a persistent stream
//! and never reads beyond the current buffer. Object handles are registered
//! before recursive contents are decoded,
//! preserving shared references and cycles in the arena graph.

use crate::graph::{
    ArrayElements, ClassData, ClassDescriptor, ClassField, ClassId, CustomData, FieldValue,
    GraphBuilder, GraphError, JavaString, NodeId, ObjectGraph, PrimitiveValue, ValueNode,
};
use crate::limits::{DecodeBudget, DecodeError, DecodeLimits};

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
const TC_EXCEPTION: u8 = 0x7b;
const TC_LONGSTRING: u8 = 0x7c;
const TC_PROXYCLASSDESC: u8 = 0x7d;
const TC_ENUM: u8 = 0x7e;

const SC_WRITE_METHOD: u8 = 0x01;
const SC_SERIALIZABLE: u8 = 0x02;
const SC_EXTERNALIZABLE: u8 = 0x04;
const SC_BLOCK_DATA: u8 = 0x08;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum JavaSerError {
    UnexpectedEof,
    InvalidStreamHeader,
    UnsupportedStreamVersion(u16),
    InvalidToken(u8),
    UnexpectedReset,
    InvalidHandle(u32),
    HandleKindMismatch(u32),
    InvalidLength(i64),
    InvalidModifiedUtf8,
    InvalidUtf16,
    InvalidStringReference,
    MissingClassDescriptor,
    UnsupportedClassFlags(u8),
    UnsupportedLegacyExternalizable,
    Graph(GraphError),
    Budget(DecodeError),
}

impl From<GraphError> for JavaSerError {
    fn from(value: GraphError) -> Self {
        Self::Graph(value)
    }
}

impl From<DecodeError> for JavaSerError {
    fn from(value: DecodeError) -> Self {
        Self::Budget(value)
    }
}

#[derive(Clone, Debug, PartialEq)]
pub enum StreamItem {
    BlockData(Vec<u8>),
    Object(NodeId),
    Null,
    Reset,
}

#[derive(Clone, Debug, PartialEq)]
pub struct DecodedStream {
    pub graph: ObjectGraph,
    pub items: Vec<StreamItem>,
}

/// A prefix decode that consumes only the requested number of Java stream
/// items, leaving trailing bytes available for the next message on a socket.
#[derive(Clone, Debug, PartialEq)]
pub struct DecodedPrefix {
    pub graph: ObjectGraph,
    pub items: Vec<StreamItem>,
    pub bytes_consumed: usize,
}

pub fn decode_stream(bytes: &[u8], limits: DecodeLimits) -> Result<DecodedStream, JavaSerError> {
    // This API consumes one complete in-memory stream, so reject oversized input
    // before even parsing the four-byte stream header. Prefix decoding below
    // instead accounts for bytes incrementally because its slice may contain
    // subsequent messages on a persistent socket.
    DecodeBudget::new(limits).check_message_bytes(bytes.len())?;
    let mut reader = ObjectStreamReader::new(bytes, limits)?;
    let mut items = Vec::new();

    while let Some(item) = reader.read_next_item()? {
        reader.budget.charge_collection(1)?;
        items.push(item);
    }

    Ok(DecodedStream {
        graph: reader.builder.finish()?,
        items,
    })
}

pub fn decode_objects(bytes: &[u8], limits: DecodeLimits) -> Result<ObjectGraph, JavaSerError> {
    Ok(decode_stream(bytes, limits)?.graph)
}

/// Decode exactly `item_count` stream items from an already-open
/// ObjectOutputStream body (the stream header has already been consumed).
/// This supports persistent sockets where multiple records share one stream.
pub fn decode_prefix_items(
    bytes: &[u8],
    limits: DecodeLimits,
    item_count: usize,
) -> Result<DecodedPrefix, JavaSerError> {
    let mut reader = ObjectStreamReader::new_body(bytes, limits);
    reader.budget.charge_collection(item_count)?;
    let mut items = Vec::with_capacity(item_count);

    for _ in 0..item_count {
        let item = reader
            .read_next_item()?
            .ok_or(JavaSerError::UnexpectedEof)?;
        items.push(item);
    }

    Ok(DecodedPrefix {
        graph: reader.builder.finish()?,
        items,
        bytes_consumed: reader.position,
    })
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
enum Handle {
    Class(ClassId),
    Node(NodeId),
}

struct ObjectStreamReader<'a> {
    bytes: &'a [u8],
    position: usize,
    budget: DecodeBudget,
    handles: Vec<Handle>,
    builder: GraphBuilder,
}

impl<'a> ObjectStreamReader<'a> {
    fn new(bytes: &'a [u8], limits: DecodeLimits) -> Result<Self, JavaSerError> {
        let mut reader = Self::new_body(bytes, limits);
        let magic = reader.read_u16()?;
        let version = reader.read_u16()?;
        if magic != crate::STREAM_MAGIC {
            return Err(JavaSerError::InvalidStreamHeader);
        }
        if version != crate::STREAM_VERSION {
            return Err(JavaSerError::UnsupportedStreamVersion(version));
        }
        Ok(reader)
    }

    fn new_body(bytes: &'a [u8], limits: DecodeLimits) -> Self {
        Self {
            bytes,
            position: 0,
            budget: DecodeBudget::new(limits),
            handles: Vec::new(),
            builder: GraphBuilder::new(),
        }
    }

    fn read_next_item(&mut self) -> Result<Option<StreamItem>, JavaSerError> {
        if self.position == self.bytes.len() {
            return Ok(None);
        }

        let token = self.read_u8()?;
        match token {
            TC_RESET => {
                self.handles.clear();
                Ok(Some(StreamItem::Reset))
            }
            TC_BLOCKDATA => {
                let length = usize::from(self.read_u8()?);
                Ok(Some(StreamItem::BlockData(self.read_vec(length)?)))
            }
            TC_BLOCKDATALONG => {
                let length = self.read_i32()?;
                if length < 0 {
                    return Err(JavaSerError::InvalidLength(i64::from(length)));
                }
                Ok(Some(StreamItem::BlockData(self.read_vec(length as usize)?)))
            }
            _ => {
                let node = self.read_value_with_token(token, 0)?;
                if let Some(id) = node {
                    self.builder.add_root(id)?;
                    Ok(Some(StreamItem::Object(id)))
                } else {
                    Ok(Some(StreamItem::Null))
                }
            }
        }
    }

    fn read_value(&mut self, depth: usize) -> Result<Option<NodeId>, JavaSerError> {
        let token = self.read_u8()?;
        self.read_value_with_token(token, depth)
    }

    fn read_value_with_token(
        &mut self,
        token: u8,
        depth: usize,
    ) -> Result<Option<NodeId>, JavaSerError> {
        self.budget.check_depth(depth)?;
        match token {
            TC_NULL => Ok(None),
            TC_REFERENCE => {
                let wire_handle = self.read_u32()?;
                match self.lookup_handle(wire_handle)? {
                    Handle::Node(id) => Ok(Some(id)),
                    Handle::Class(_) => Err(JavaSerError::HandleKindMismatch(wire_handle)),
                }
            }
            TC_STRING => self.read_new_string(false).map(Some),
            TC_LONGSTRING => self.read_new_string(true).map(Some),
            TC_OBJECT => self.read_new_object(depth + 1).map(Some),
            TC_ARRAY => self.read_new_array(depth + 1).map(Some),
            TC_CLASS => self.read_new_class(depth + 1).map(Some),
            TC_ENUM => self.read_new_enum(depth + 1).map(Some),
            TC_RESET => Err(JavaSerError::UnexpectedReset),
            TC_EXCEPTION => Err(JavaSerError::InvalidToken(TC_EXCEPTION)),
            other => Err(JavaSerError::InvalidToken(other)),
        }
    }

    fn read_class_descriptor(&mut self, depth: usize) -> Result<Option<ClassId>, JavaSerError> {
        self.budget.check_depth(depth)?;
        let token = self.read_u8()?;
        match token {
            TC_NULL => Ok(None),
            TC_REFERENCE => {
                let wire_handle = self.read_u32()?;
                match self.lookup_handle(wire_handle)? {
                    Handle::Class(id) => Ok(Some(id)),
                    Handle::Node(_) => Err(JavaSerError::HandleKindMismatch(wire_handle)),
                }
            }
            TC_CLASSDESC => self.read_new_class_descriptor(depth + 1).map(Some),
            TC_PROXYCLASSDESC => self.read_new_proxy_descriptor(depth + 1).map(Some),
            other => Err(JavaSerError::InvalidToken(other)),
        }
    }

    fn read_new_class_descriptor(&mut self, depth: usize) -> Result<ClassId, JavaSerError> {
        self.budget.check_depth(depth)?;
        let name = self.read_utf()?;
        self.budget.charge_string_bytes(name.len())?;
        let serial_version_uid = self.read_i64()?;

        let id = self.builder.reserve_class()?;
        self.push_handle(Handle::Class(id))?;

        let flags = self.read_u8()?;
        let field_count = usize::from(self.read_u16()?);
        self.budget.charge_collection(field_count)?;
        let mut fields = Vec::with_capacity(field_count);

        for _ in 0..field_count {
            let type_code = self.read_u8()?;
            let field_name = self.read_utf()?;
            self.budget.charge_field_name_bytes(field_name.len())?;
            let signature = if type_code == b'L' || type_code == b'[' {
                Some(self.read_string_text(depth + 1)?)
            } else {
                None
            };
            fields.push(ClassField {
                name: field_name,
                type_code,
                signature,
            });
        }

        let annotations = self.read_annotations(depth + 1)?;
        let superclass = self.read_class_descriptor(depth + 1)?;
        self.builder.define_class(
            id,
            ClassDescriptor {
                name,
                serial_version_uid,
                flags,
                fields,
                proxy_interfaces: Vec::new(),
                annotations,
                superclass,
            },
        )?;
        Ok(id)
    }

    fn read_new_proxy_descriptor(&mut self, depth: usize) -> Result<ClassId, JavaSerError> {
        self.budget.check_depth(depth)?;
        let id = self.builder.reserve_class()?;
        self.push_handle(Handle::Class(id))?;

        let count = self.read_i32()?;
        if count < 0 {
            return Err(JavaSerError::InvalidLength(i64::from(count)));
        }
        let count = count as usize;
        self.budget.charge_collection(count)?;

        let mut proxy_interfaces = Vec::with_capacity(count);
        for _ in 0..count {
            let interface = self.read_utf()?;
            self.budget.charge_string_bytes(interface.len())?;
            proxy_interfaces.push(interface);
        }

        let annotations = self.read_annotations(depth + 1)?;
        let superclass = self.read_class_descriptor(depth + 1)?;
        self.builder.define_class(
            id,
            ClassDescriptor {
                name: "<java-proxy-class>".into(),
                serial_version_uid: 0,
                flags: SC_SERIALIZABLE,
                fields: Vec::new(),
                proxy_interfaces,
                annotations,
                superclass,
            },
        )?;
        Ok(id)
    }

    fn read_new_object(&mut self, depth: usize) -> Result<NodeId, JavaSerError> {
        self.budget.check_depth(depth)?;
        let class = self
            .read_class_descriptor(depth + 1)?
            .ok_or(JavaSerError::MissingClassDescriptor)?;

        self.budget.charge_node()?;
        let node = self.builder.reserve_node()?;
        self.push_handle(Handle::Node(node))?;

        // Keep only the data needed while recursively reading object fields.
        // Cloning ClassDescriptor here duplicated class/field/signature strings for
        // every object even though only flags and field type codes are consulted.
        let mut hierarchy = Vec::new();
        let mut current = Some(class);
        while let Some(class_id) = current {
            let descriptor = self
                .builder
                .class_descriptor(class_id)
                .ok_or(JavaSerError::MissingClassDescriptor)?;
            current = descriptor.superclass;
            hierarchy.push(class_id);
            self.budget.check_depth(depth + hierarchy.len())?;
        }
        hierarchy.reverse();

        let mut field_types = Vec::new();
        let mut layouts = Vec::with_capacity(hierarchy.len());
        for class_id in hierarchy {
            let descriptor = self
                .builder
                .class_descriptor(class_id)
                .ok_or(JavaSerError::MissingClassDescriptor)?;
            let start = field_types.len();
            let flags = descriptor.flags;
            field_types.extend(descriptor.fields.iter().map(|field| field.type_code));
            layouts.push((class_id, flags, start, field_types.len()));
        }

        let mut class_data = Vec::with_capacity(layouts.len());
        for (class_id, flags, start, end) in layouts {
            let mut fields = Vec::new();
            let mut custom_data = Vec::new();

            if flags & SC_EXTERNALIZABLE != 0 {
                if flags & SC_BLOCK_DATA == 0 {
                    return Err(JavaSerError::UnsupportedLegacyExternalizable);
                }
                custom_data = self.read_annotations(depth + 1)?;
            } else if flags & SC_SERIALIZABLE != 0 {
                self.budget.charge_collection(end - start)?;
                fields.reserve(end - start);
                for &type_code in &field_types[start..end] {
                    fields.push(self.read_field_value(type_code, depth + 1)?);
                }
                if flags & SC_WRITE_METHOD != 0 {
                    custom_data = self.read_annotations(depth + 1)?;
                }
            } else if start != end {
                return Err(JavaSerError::UnsupportedClassFlags(flags));
            }

            class_data.push(ClassData {
                class: class_id,
                fields,
                custom_data,
            });
        }

        self.builder
            .define_node(node, ValueNode::Object { class_data })?;
        Ok(node)
    }

    fn read_new_array(&mut self, depth: usize) -> Result<NodeId, JavaSerError> {
        self.budget.check_depth(depth)?;
        let class = self
            .read_class_descriptor(depth + 1)?
            .ok_or(JavaSerError::MissingClassDescriptor)?;
        let (component, class_flags) = {
            let descriptor = self
                .builder
                .class_descriptor(class)
                .ok_or(JavaSerError::MissingClassDescriptor)?;
            (descriptor.name.as_bytes().get(1).copied(), descriptor.flags)
        };

        let length = self.read_i32()?;
        if length < 0 {
            return Err(JavaSerError::InvalidLength(i64::from(length)));
        }
        let length = length as usize;
        self.budget.charge_collection(length)?;

        self.budget.charge_node()?;
        let node = self.builder.reserve_node()?;
        self.push_handle(Handle::Node(node))?;

        let elements = match component {
            Some(code @ (b'Z' | b'B' | b'C' | b'S' | b'I' | b'J' | b'F' | b'D')) => {
                let mut values = Vec::with_capacity(length);
                for _ in 0..length {
                    values.push(self.read_primitive(code)?);
                }
                ArrayElements::Primitive(values)
            }
            Some(b'L' | b'[') => {
                let mut values = Vec::with_capacity(length);
                for _ in 0..length {
                    values.push(self.read_value(depth + 1)?);
                }
                ArrayElements::References(values)
            }
            _ => return Err(JavaSerError::UnsupportedClassFlags(class_flags)),
        };

        self.builder
            .define_node(node, ValueNode::Array { class, elements })?;
        Ok(node)
    }

    fn read_new_class(&mut self, depth: usize) -> Result<NodeId, JavaSerError> {
        let class = self
            .read_class_descriptor(depth + 1)?
            .ok_or(JavaSerError::MissingClassDescriptor)?;
        self.budget.charge_node()?;
        let node = self.builder.reserve_node()?;
        self.push_handle(Handle::Node(node))?;
        self.builder.define_node(node, ValueNode::Class(class))?;
        Ok(node)
    }

    fn read_new_enum(&mut self, depth: usize) -> Result<NodeId, JavaSerError> {
        let class = self
            .read_class_descriptor(depth + 1)?
            .ok_or(JavaSerError::MissingClassDescriptor)?;
        self.budget.charge_node()?;
        let node = self.builder.reserve_node()?;
        self.push_handle(Handle::Node(node))?;
        let constant = self.read_string_node(depth + 1)?;
        self.builder
            .define_node(node, ValueNode::Enum { class, constant })?;
        Ok(node)
    }

    fn read_field_value(
        &mut self,
        type_code: u8,
        depth: usize,
    ) -> Result<FieldValue, JavaSerError> {
        match type_code {
            b'B' | b'C' | b'D' | b'F' | b'I' | b'J' | b'S' | b'Z' => {
                Ok(FieldValue::Primitive(self.read_primitive(type_code)?))
            }
            b'L' | b'[' => Ok(FieldValue::Reference(self.read_value(depth)?)),
            other => Err(JavaSerError::InvalidToken(other)),
        }
    }

    fn read_primitive(&mut self, type_code: u8) -> Result<PrimitiveValue, JavaSerError> {
        match type_code {
            b'Z' => Ok(PrimitiveValue::Boolean(self.read_u8()? != 0)),
            b'B' => Ok(PrimitiveValue::Byte(self.read_u8()? as i8)),
            b'C' => Ok(PrimitiveValue::Char(self.read_u16()?)),
            b'S' => Ok(PrimitiveValue::Short(self.read_i16()?)),
            b'I' => Ok(PrimitiveValue::Int(self.read_i32()?)),
            b'J' => Ok(PrimitiveValue::Long(self.read_i64()?)),
            b'F' => Ok(PrimitiveValue::Float(f32::from_bits(self.read_u32()?))),
            b'D' => Ok(PrimitiveValue::Double(f64::from_bits(self.read_u64()?))),
            other => Err(JavaSerError::InvalidToken(other)),
        }
    }

    fn read_annotations(&mut self, depth: usize) -> Result<Vec<CustomData>, JavaSerError> {
        self.budget.check_depth(depth)?;
        let mut annotations = Vec::new();
        loop {
            let token = self.read_u8()?;
            if token == TC_ENDBLOCKDATA {
                return Ok(annotations);
            }
            self.budget.charge_collection(1)?;
            match token {
                TC_BLOCKDATA => {
                    let length = usize::from(self.read_u8()?);
                    annotations.push(CustomData::Block(self.read_vec(length)?));
                }
                TC_BLOCKDATALONG => {
                    let length = self.read_i32()?;
                    if length < 0 {
                        return Err(JavaSerError::InvalidLength(i64::from(length)));
                    }
                    annotations.push(CustomData::Block(self.read_vec(length as usize)?));
                }
                _ => match self.read_value_with_token(token, depth + 1)? {
                    Some(id) => annotations.push(CustomData::Value(id)),
                    None => annotations.push(CustomData::Null),
                },
            }
        }
    }

    fn read_string_text(&mut self, depth: usize) -> Result<String, JavaSerError> {
        let node = self
            .read_value(depth)?
            .ok_or(JavaSerError::InvalidStringReference)?;
        match self.builder.node_value(node) {
            Some(ValueNode::String(value)) => {
                value.try_to_string().ok_or(JavaSerError::InvalidUtf16)
            }
            _ => Err(JavaSerError::InvalidStringReference),
        }
    }

    fn read_string_node(&mut self, depth: usize) -> Result<JavaString, JavaSerError> {
        let node = self
            .read_value(depth)?
            .ok_or(JavaSerError::InvalidStringReference)?;
        match self.builder.node_value(node) {
            Some(ValueNode::String(value)) => Ok(value.clone()),
            _ => Err(JavaSerError::InvalidStringReference),
        }
    }

    fn read_new_string(&mut self, long: bool) -> Result<NodeId, JavaSerError> {
        let length = if long {
            let length = self.read_u64()?;
            usize::try_from(length).map_err(|_| JavaSerError::InvalidLength(i64::MAX))?
        } else {
            usize::from(self.read_u16()?)
        };
        self.budget.charge_string_bytes(length)?;
        let value = decode_modified_utf8(self.read_slice(length)?)?;

        self.budget.charge_node()?;
        let node = self.builder.reserve_node()?;
        self.push_handle(Handle::Node(node))?;
        self.builder.define_node(node, ValueNode::String(value))?;
        Ok(node)
    }

    fn push_handle(&mut self, handle: Handle) -> Result<(), JavaSerError> {
        self.budget.charge_handle()?;
        self.handles.push(handle);
        Ok(())
    }

    fn lookup_handle(&self, wire_handle: u32) -> Result<Handle, JavaSerError> {
        let index = wire_handle
            .checked_sub(BASE_WIRE_HANDLE)
            .ok_or(JavaSerError::InvalidHandle(wire_handle))? as usize;
        self.handles
            .get(index)
            .copied()
            .ok_or(JavaSerError::InvalidHandle(wire_handle))
    }

    fn read_utf(&mut self) -> Result<String, JavaSerError> {
        let length = usize::from(self.read_u16()?);
        decode_modified_utf8(self.read_slice(length)?)?
            .try_to_string()
            .ok_or(JavaSerError::InvalidUtf16)
    }

    fn read_vec(&mut self, length: usize) -> Result<Vec<u8>, JavaSerError> {
        Ok(self.read_slice(length)?.to_vec())
    }

    fn read_slice(&mut self, length: usize) -> Result<&'a [u8], JavaSerError> {
        let end = self
            .position
            .checked_add(length)
            .ok_or(JavaSerError::InvalidLength(i64::MAX))?;
        self.budget.check_message_bytes(end)?;
        if end > self.bytes.len() {
            return Err(JavaSerError::UnexpectedEof);
        }
        let result = &self.bytes[self.position..end];
        self.position = end;
        Ok(result)
    }

    fn read_u8(&mut self) -> Result<u8, JavaSerError> {
        Ok(self.read_slice(1)?[0])
    }

    fn read_u16(&mut self) -> Result<u16, JavaSerError> {
        Ok(u16::from_be_bytes(
            self.read_slice(2)?.try_into().expect("two bytes"),
        ))
    }

    fn read_i16(&mut self) -> Result<i16, JavaSerError> {
        Ok(i16::from_be_bytes(
            self.read_slice(2)?.try_into().expect("two bytes"),
        ))
    }

    fn read_u32(&mut self) -> Result<u32, JavaSerError> {
        Ok(u32::from_be_bytes(
            self.read_slice(4)?.try_into().expect("four bytes"),
        ))
    }

    fn read_i32(&mut self) -> Result<i32, JavaSerError> {
        Ok(i32::from_be_bytes(
            self.read_slice(4)?.try_into().expect("four bytes"),
        ))
    }

    fn read_u64(&mut self) -> Result<u64, JavaSerError> {
        Ok(u64::from_be_bytes(
            self.read_slice(8)?.try_into().expect("eight bytes"),
        ))
    }

    fn read_i64(&mut self) -> Result<i64, JavaSerError> {
        Ok(i64::from_be_bytes(
            self.read_slice(8)?.try_into().expect("eight bytes"),
        ))
    }
}

fn decode_modified_utf8(bytes: &[u8]) -> Result<JavaString, JavaSerError> {
    let mut units = Vec::with_capacity(bytes.len());
    let mut index = 0;

    while index < bytes.len() {
        let first = bytes[index];
        if (0x01..=0x7f).contains(&first) {
            units.push(u16::from(first));
            index += 1;
            continue;
        }

        if first & 0xe0 == 0xc0 {
            if index + 1 >= bytes.len() {
                return Err(JavaSerError::InvalidModifiedUtf8);
            }
            let second = bytes[index + 1];
            if second & 0xc0 != 0x80 {
                return Err(JavaSerError::InvalidModifiedUtf8);
            }
            let value = (u16::from(first & 0x1f) << 6) | u16::from(second & 0x3f);
            if value != 0 && value < 0x80 {
                return Err(JavaSerError::InvalidModifiedUtf8);
            }
            units.push(value);
            index += 2;
            continue;
        }

        if first & 0xf0 == 0xe0 {
            if index + 2 >= bytes.len() {
                return Err(JavaSerError::InvalidModifiedUtf8);
            }
            let second = bytes[index + 1];
            let third = bytes[index + 2];
            if second & 0xc0 != 0x80 || third & 0xc0 != 0x80 {
                return Err(JavaSerError::InvalidModifiedUtf8);
            }
            let value = (u16::from(first & 0x0f) << 12)
                | (u16::from(second & 0x3f) << 6)
                | u16::from(third & 0x3f);
            if value < 0x0800 {
                return Err(JavaSerError::InvalidModifiedUtf8);
            }
            units.push(value);
            index += 3;
            continue;
        }

        return Err(JavaSerError::InvalidModifiedUtf8);
    }

    Ok(JavaString::from_utf16_units(units))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn prefix_decode_leaves_following_persistent_stream_bytes_unconsumed() {
        let bytes = [
            0x77, 0x01, 0x16, // version 22
            0x79, // reset
            0x74, 0x00, 0x01, b'x', 0x77, 0x01, 0x16, // next message prefix
        ];
        let prefix = decode_prefix_items(&bytes, DecodeLimits::default(), 3).unwrap();
        assert_eq!(prefix.bytes_consumed, 8);
        assert_eq!(prefix.items.len(), 3);
        assert_eq!(prefix.graph.roots(), &[NodeId(0)]);
        assert_eq!(&bytes[prefix.bytes_consumed..], &[0x77, 0x01, 0x16]);
    }

    #[test]
    fn custom_data_annotations_obey_the_collection_budget() {
        let mut bytes = vec![0xac, 0xed, 0x00, 0x05, TC_OBJECT, TC_CLASSDESC];
        let name = b"fixture.Annotated";
        bytes.extend_from_slice(&(name.len() as u16).to_be_bytes());
        bytes.extend_from_slice(name);
        bytes.extend_from_slice(&1_i64.to_be_bytes());
        bytes.push(SC_SERIALIZABLE | SC_WRITE_METHOD);
        bytes.extend_from_slice(&0_u16.to_be_bytes());
        bytes.push(TC_ENDBLOCKDATA);
        bytes.push(TC_NULL);
        for _ in 0..3 {
            bytes.extend_from_slice(&[TC_BLOCKDATA, 0]);
        }
        bytes.push(TC_ENDBLOCKDATA);

        let limits = DecodeLimits {
            max_collection_elements: 2,
            ..DecodeLimits::default()
        };
        assert_eq!(
            decode_stream(&bytes, limits),
            Err(JavaSerError::Budget(DecodeError::CollectionLimitExceeded {
                limit: 2,
                actual: 3,
            }))
        );
    }

    #[test]
    fn reads_jdk_string_stream() {
        let bytes = [
            0xac, 0xed, 0x00, 0x05, 0x74, 0x00, 0x05, b'h', b'e', b'l', b'l', b'o',
        ];
        let stream = decode_stream(&bytes, DecodeLimits::default()).unwrap();
        assert_eq!(stream.items, [StreamItem::Object(NodeId(0))]);
        assert_eq!(stream.graph.roots(), [NodeId(0)]);
        assert_eq!(
            stream.graph.node(NodeId(0)),
            Some(&ValueNode::String("hello".into()))
        );
    }

    #[test]
    fn reads_serializable_object_with_primitive_field() {
        let bytes = [
            0xac, 0xed, 0x00, 0x05, 0x73, 0x72, 0x00, 0x0c, b'd', b'e', b'm', b'o', b'.', b'C',
            b'o', b'u', b'n', b't', b'e', b'r', 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01,
            0x02, 0x00, 0x01, b'I', 0x00, 0x01, b'n', 0x78, 0x70, 0x00, 0x00, 0x00, 0x2a,
        ];

        let graph = decode_objects(&bytes, DecodeLimits::default()).unwrap();
        let Some(ValueNode::Object { class_data }) = graph.node(NodeId(0)) else {
            panic!("expected object");
        };
        assert_eq!(class_data.len(), 1);
        assert_eq!(
            class_data[0].fields,
            [FieldValue::Primitive(PrimitiveValue::Int(42))]
        );
    }

    #[test]
    fn resolves_self_reference_using_early_object_handle() {
        let bytes = [
            0xac, 0xed, 0x00, 0x05, 0x73, 0x72, 0x00, 0x09, b'd', b'e', b'm', b'o', b'.', b'N',
            b'o', b'd', b'e', 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x02, 0x00, 0x01,
            b'L', 0x00, 0x04, b's', b'e', b'l', b'f', 0x74, 0x00, 0x0b, b'L', b'd', b'e', b'm',
            b'o', b'.', b'N', b'o', b'd', b'e', b';', 0x78, 0x70, 0x71, 0x00, 0x7e, 0x00, 0x02,
        ];

        let graph = decode_objects(&bytes, DecodeLimits::default()).unwrap();
        let root = graph.roots()[0];
        let Some(ValueNode::Object { class_data }) = graph.node(root) else {
            panic!("expected object");
        };
        assert_eq!(class_data[0].fields, [FieldValue::Reference(Some(root))]);
    }

    #[test]
    fn retains_block_data_and_reset_order() {
        let bytes = [
            0xac, 0xed, 0x00, 0x05, 0x77, 0x02, 0xaa, 0xbb, 0x74, 0x00, 0x01, b'x', 0x79, 0x74,
            0x00, 0x01, b'x',
        ];
        let stream = decode_stream(&bytes, DecodeLimits::default()).unwrap();
        assert_eq!(
            stream.items,
            [
                StreamItem::BlockData(vec![0xaa, 0xbb]),
                StreamItem::Object(NodeId(0)),
                StreamItem::Reset,
                StreamItem::Object(NodeId(1)),
            ]
        );
    }

    #[test]
    fn rejects_message_over_limit_before_reading() {
        let bytes = [0xac, 0xed, 0x00, 0x05, 0x74, 0x00, 0x00];
        let limits = DecodeLimits {
            max_message_bytes: 4,
            ..DecodeLimits::default()
        };
        assert_eq!(
            decode_stream(&bytes, limits),
            Err(JavaSerError::Budget(DecodeError::MessageTooLarge {
                limit: 4,
                actual: bytes.len(),
            }))
        );
    }

    #[test]
    fn preserves_unpaired_surrogate_units_in_java_strings() {
        let value = decode_modified_utf8(&[0xed, 0xa0, 0x80]).unwrap();
        assert_eq!(value.as_utf16_units(), &[0xd800]);
        assert_eq!(value.try_to_string(), None);
    }

    #[test]
    fn decodes_modified_utf8_nul_and_surrogate_pair() {
        assert_eq!(
            decode_modified_utf8(&[0xc0, 0x80])
                .unwrap()
                .try_to_string()
                .as_deref(),
            Some("\0")
        );
        assert_eq!(
            decode_modified_utf8(&[0xed, 0xa0, 0xbd, 0xed, 0xb8, 0x80])
                .unwrap()
                .try_to_string()
                .as_deref(),
            Some("😀")
        );
    }
}
