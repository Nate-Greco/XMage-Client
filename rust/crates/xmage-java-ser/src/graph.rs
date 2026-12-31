//! Lossless arena representation for a Java serialization object graph.

use std::borrow::Borrow;
use std::mem::size_of;

#[derive(Clone, Copy, Debug, Eq, Hash, Ord, PartialEq, PartialOrd)]
pub struct NodeId(pub u32);

#[derive(Clone, Copy, Debug, Eq, Hash, Ord, PartialEq, PartialOrd)]
pub struct ClassId(pub u32);

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct ClassField {
    pub name: String,
    /// Java serialization field type code (B, C, D, F, I, J, S, Z, L or [).
    pub type_code: u8,
    /// JVM field signature for object and array fields, when applicable.
    pub signature: Option<String>,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct ClassDescriptor {
    pub name: String,
    pub serial_version_uid: i64,
    pub flags: u8,
    pub fields: Vec<ClassField>,
    /// Populated for TC_PROXYCLASSDESC; empty for ordinary descriptors.
    pub proxy_interfaces: Vec<String>,
    /// Class-level annotation objects and block-data records.
    pub annotations: Vec<CustomData>,
    pub superclass: Option<ClassId>,
}

#[derive(Clone, Debug, PartialEq)]
pub enum PrimitiveValue {
    Boolean(bool),
    Byte(i8),
    Char(u16),
    Short(i16),
    Int(i32),
    Long(i64),
    Float(f32),
    Double(f64),
}

#[derive(Clone, Debug, PartialEq)]
pub enum FieldValue {
    Primitive(PrimitiveValue),
    Reference(Option<NodeId>),
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub enum CustomData {
    /// Bytes emitted through ObjectOutputStream block-data mode.
    Block(Vec<u8>),
    /// A nested object, array, string, enum or class value.
    Value(NodeId),
    /// Explicit null written inside a custom annotation block.
    Null,
}

#[derive(Clone, Debug, PartialEq)]
pub struct ClassData {
    pub class: ClassId,
    /// Values in descriptor field order, not alphabetic order.
    pub fields: Vec<FieldValue>,
    /// writeObject/custom data belonging to this class in the hierarchy.
    pub custom_data: Vec<CustomData>,
}

#[derive(Clone, Debug, PartialEq)]
pub enum ArrayElements {
    Primitive(Vec<PrimitiveValue>),
    References(Vec<Option<NodeId>>),
}

/// Java strings are UTF-16 code units, not Rust UTF-8 strings. Keeping the
/// units directly preserves values containing unpaired surrogate code units.
#[derive(Clone, Debug, Default, Eq, Hash, PartialEq)]
pub struct JavaString(Vec<u16>);

impl JavaString {
    pub fn from_utf16_units(units: Vec<u16>) -> Self {
        Self(units)
    }

    pub fn as_utf16_units(&self) -> &[u16] {
        &self.0
    }

    /// Returns None for a Java string containing an unpaired surrogate.
    pub fn try_to_string(&self) -> Option<String> {
        String::from_utf16(&self.0).ok()
    }

    /// Capacity of the UTF-16 backing allocation, excluding the inline Vec header.
    pub fn estimated_heap_bytes(&self) -> usize {
        self.0.capacity().saturating_mul(size_of::<u16>())
    }
}

impl From<&str> for JavaString {
    fn from(value: &str) -> Self {
        Self(value.encode_utf16().collect())
    }
}

impl From<String> for JavaString {
    fn from(value: String) -> Self {
        Self(value.encode_utf16().collect())
    }
}

impl Borrow<[u16]> for JavaString {
    fn borrow(&self) -> &[u16] {
        self.as_utf16_units()
    }
}

#[derive(Clone, Debug, PartialEq)]
pub enum ValueNode {
    String(JavaString),
    Enum {
        class: ClassId,
        constant: JavaString,
    },
    Object {
        class_data: Vec<ClassData>,
    },
    Array {
        class: ClassId,
        elements: ArrayElements,
    },
    /// java.lang.Class objects refer to a descriptor, not an object node.
    Class(ClassId),
}

/// A Java serialization stream segment. Node references are indices into this
/// arena, so shared references and cycles do not require recursive allocations.
#[derive(Debug, Default)]
pub struct ObjectGraph {
    classes: Vec<ClassDescriptor>,
    nodes: Vec<ValueNode>,
    roots: Vec<NodeId>,
    estimated_heap_bytes: usize,
}

impl Clone for ObjectGraph {
    fn clone(&self) -> Self {
        let mut graph = Self {
            classes: self.classes.clone(),
            nodes: self.nodes.clone(),
            roots: self.roots.clone(),
            estimated_heap_bytes: 0,
        };
        graph.estimated_heap_bytes = estimate_graph_heap_bytes(&graph);
        graph
    }
}

impl PartialEq for ObjectGraph {
    fn eq(&self, other: &Self) -> bool {
        self.classes == other.classes && self.nodes == other.nodes && self.roots == other.roots
    }
}

impl ObjectGraph {
    pub fn classes(&self) -> &[ClassDescriptor] {
        &self.classes
    }

    pub fn nodes(&self) -> &[ValueNode] {
        &self.nodes
    }

    pub fn roots(&self) -> &[NodeId] {
        &self.roots
    }

    pub fn node(&self, id: NodeId) -> Option<&ValueNode> {
        self.nodes.get(id.0 as usize)
    }

    pub fn class(&self, id: ClassId) -> Option<&ClassDescriptor> {
        self.classes.get(id.0 as usize)
    }

    /// Estimated heap bytes owned by this immutable graph, cached when it is
    /// finalized. The estimate uses Vec/String capacities and excludes allocator
    /// metadata and the inline ObjectGraph value.
    pub fn estimated_heap_bytes(&self) -> usize {
        self.estimated_heap_bytes
    }
}

fn estimate_graph_heap_bytes(graph: &ObjectGraph) -> usize {
    let mut bytes = graph
        .classes
        .capacity()
        .saturating_mul(size_of::<ClassDescriptor>())
        .saturating_add(graph.nodes.capacity().saturating_mul(size_of::<ValueNode>()))
        .saturating_add(graph.roots.capacity().saturating_mul(size_of::<NodeId>()));

    for descriptor in &graph.classes {
        bytes = bytes
            .saturating_add(descriptor.name.capacity())
            .saturating_add(
                descriptor
                    .fields
                    .capacity()
                    .saturating_mul(size_of::<ClassField>()),
            )
            .saturating_add(
                descriptor
                    .proxy_interfaces
                    .capacity()
                    .saturating_mul(size_of::<String>()),
            )
            .saturating_add(custom_data_heap_bytes(&descriptor.annotations, descriptor.annotations.capacity()));

        for field in &descriptor.fields {
            bytes = bytes
                .saturating_add(field.name.capacity())
                .saturating_add(field.signature.as_ref().map_or(0, String::capacity));
        }
        for interface in &descriptor.proxy_interfaces {
            bytes = bytes.saturating_add(interface.capacity());
        }
    }

    for node in &graph.nodes {
        bytes = bytes.saturating_add(value_node_heap_bytes(node));
    }
    bytes
}

fn custom_data_heap_bytes(values: &[CustomData], capacity: usize) -> usize {
    capacity.saturating_mul(size_of::<CustomData>())
        .saturating_add(values.iter().fold(0usize, |bytes, value| {
            bytes.saturating_add(match value {
                CustomData::Block(block) => block.capacity(),
                CustomData::Value(_) | CustomData::Null => 0,
            })
        }))
}

fn class_data_heap_bytes(values: &[ClassData], capacity: usize) -> usize {
    capacity.saturating_mul(size_of::<ClassData>())
        .saturating_add(values.iter().fold(0usize, |bytes, value| {
            bytes
                .saturating_add(value.fields.capacity().saturating_mul(size_of::<FieldValue>()))
                .saturating_add(custom_data_heap_bytes(&value.custom_data, value.custom_data.capacity()))
        }))
}

fn value_node_heap_bytes(node: &ValueNode) -> usize {
    match node {
        ValueNode::String(value) => value.estimated_heap_bytes(),
        ValueNode::Enum { constant, .. } => constant.estimated_heap_bytes(),
        ValueNode::Object { class_data } => class_data_heap_bytes(class_data, class_data.capacity()),
        ValueNode::Array { elements, .. } => match elements {
            ArrayElements::Primitive(values) => values.capacity().saturating_mul(size_of::<PrimitiveValue>()),
            ArrayElements::References(values) => values.capacity().saturating_mul(size_of::<Option<NodeId>>()),
        },
        ValueNode::Class(_) => 0,
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum GraphError {
    TooManyNodes,
    TooManyClasses,
    InvalidNodeId(NodeId),
    InvalidClassId(ClassId),
    ClassAlreadyDefined(ClassId),
    ClassNotDefined(ClassId),
    NodeAlreadyDefined(NodeId),
    NodeNotDefined(NodeId),
    EmptyObjectClassData,
    InvalidObjectClassDataHierarchy,
    InvalidProxyClassDescriptor,
    CyclicClassDescriptorHierarchy,
    InvalidClassFieldDescriptor(ClassId),
    InvalidObjectFieldValue { class: ClassId, field_index: usize },
    InvalidArrayClassDescriptor(ClassId),
    InvalidArrayElementValue { class: ClassId, element_index: usize },
    InvalidEnumClassDescriptor(ClassId),
}

/// Builds graphs in two phases: reserve IDs first, then define nodes. This
/// permits self-references and cycles while retaining one contiguous arena.
#[derive(Default)]
pub struct GraphBuilder {
    classes: Vec<Option<ClassDescriptor>>,
    nodes: Vec<Option<ValueNode>>,
    roots: Vec<NodeId>,
}

impl GraphBuilder {
    pub fn new() -> Self {
        Self::default()
    }

    /// Reserve a descriptor handle before its descriptor is completely read.
    /// Java writes a class descriptor before recursively writing its superclass,
    /// so this permits superclass handles to be forward references.
    pub fn reserve_class(&mut self) -> Result<ClassId, GraphError> {
        let index = u32::try_from(self.classes.len()).map_err(|_| GraphError::TooManyClasses)?;
        self.classes.push(None);
        Ok(ClassId(index))
    }

    pub fn define_class(
        &mut self,
        id: ClassId,
        descriptor: ClassDescriptor,
    ) -> Result<(), GraphError> {
        if id.0 as usize >= self.classes.len() {
            return Err(GraphError::InvalidClassId(id));
        }
        if let Some(parent) = descriptor.superclass {
            if parent.0 as usize >= self.classes.len() {
                return Err(GraphError::InvalidClassId(parent));
            }
        }

        let slot = &mut self.classes[id.0 as usize];
        if slot.is_some() {
            return Err(GraphError::ClassAlreadyDefined(id));
        }
        *slot = Some(descriptor);
        Ok(())
    }

    /// Convenience path for descriptors whose superclass was already reserved.
    pub fn add_class(&mut self, descriptor: ClassDescriptor) -> Result<ClassId, GraphError> {
        let id = self.reserve_class()?;
        self.define_class(id, descriptor)?;
        Ok(id)
    }

    pub fn class_descriptor(&self, id: ClassId) -> Option<&ClassDescriptor> {
        self.classes.get(id.0 as usize)?.as_ref()
    }

    pub fn node_value(&self, id: NodeId) -> Option<&ValueNode> {
        self.nodes.get(id.0 as usize)?.as_ref()
    }

    pub fn reserve_node(&mut self) -> Result<NodeId, GraphError> {
        let index = u32::try_from(self.nodes.len()).map_err(|_| GraphError::TooManyNodes)?;
        self.nodes.push(None);
        Ok(NodeId(index))
    }

    pub fn define_node(&mut self, id: NodeId, node: ValueNode) -> Result<(), GraphError> {
        let Some(slot) = self.nodes.get_mut(id.0 as usize) else {
            return Err(GraphError::InvalidNodeId(id));
        };
        if slot.is_some() {
            return Err(GraphError::NodeAlreadyDefined(id));
        }
        slot.replace(node);
        Ok(())
    }

    pub fn add_root(&mut self, id: NodeId) -> Result<(), GraphError> {
        if id.0 as usize >= self.nodes.len() {
            return Err(GraphError::InvalidNodeId(id));
        }
        self.roots.push(id);
        Ok(())
    }

    pub fn finish(self) -> Result<ObjectGraph, GraphError> {
        let mut classes = Vec::with_capacity(self.classes.len());
        for (index, descriptor) in self.classes.into_iter().enumerate() {
            classes.push(descriptor.ok_or(GraphError::ClassNotDefined(ClassId(index as u32)))?);
        }

        let mut nodes = Vec::with_capacity(self.nodes.len());
        for (index, node) in self.nodes.into_iter().enumerate() {
            nodes.push(node.ok_or(GraphError::NodeNotDefined(NodeId(index as u32)))?);
        }

        let mut graph = ObjectGraph {
            classes,
            nodes,
            roots: self.roots,
            estimated_heap_bytes: 0,
        };
        validate_graph(&graph)?;
        graph.estimated_heap_bytes = estimate_graph_heap_bytes(&graph);
        Ok(graph)
    }
}

fn valid_object_signature(signature: &str, allow_binary_dots: bool) -> bool {
    let Some(name) = signature.strip_prefix('L').and_then(|name| name.strip_suffix(';')) else {
        return false;
    };
    let separator = if allow_binary_dots { '.' } else { '/' };
    let other_separator = if allow_binary_dots { '/' } else { '.' };

    !name.is_empty()
        && !name.contains(other_separator)
        && !name.contains(';')
        && !name.contains('[')
        && name.split(separator).all(|part| !part.is_empty())
}

fn array_component_type(signature: &str, allow_binary_dots: bool) -> Option<u8> {
    let bytes = signature.as_bytes();
    if bytes.first() != Some(&b'[') {
        return None;
    }
    let dimensions = bytes.iter().take_while(|byte| **byte == b'[').count();
    if dimensions > 255 {
        return None;
    }
    let component = &signature[dimensions..];
    let component_type = if component.len() == 1
        && matches!(component.as_bytes()[0], b'B' | b'C' | b'D' | b'F' | b'I' | b'J' | b'S' | b'Z')
    {
        component.as_bytes()[0]
    } else if valid_object_signature(component, allow_binary_dots) {
        b'L'
    } else {
        return None;
    };

    Some(if dimensions == 1 { component_type } else { b'[' })
}

fn valid_field_descriptor(field: &ClassField) -> bool {
    match (field.type_code, field.signature.as_deref()) {
        (b'B' | b'C' | b'D' | b'F' | b'I' | b'J' | b'S' | b'Z', None) => true,
        (b'L', Some(signature)) => valid_object_signature(signature, false),
        (b'[', Some(signature)) => array_component_type(signature, false).is_some(),
        _ => false,
    }
}

fn primitive_value_matches(type_code: u8, value: &PrimitiveValue) -> bool {
    matches!(
        (type_code, value),
        (b'B', PrimitiveValue::Byte(_))
            | (b'C', PrimitiveValue::Char(_))
            | (b'D', PrimitiveValue::Double(_))
            | (b'F', PrimitiveValue::Float(_))
            | (b'I', PrimitiveValue::Int(_))
            | (b'J', PrimitiveValue::Long(_))
            | (b'S', PrimitiveValue::Short(_))
            | (b'Z', PrimitiveValue::Boolean(_))
    )
}

fn field_value_matches(type_code: u8, value: &FieldValue) -> bool {
    match value {
        FieldValue::Primitive(value) => primitive_value_matches(type_code, value),
        FieldValue::Reference(_) => matches!(type_code, b'L' | b'['),
    }
}

fn validate_graph(graph: &ObjectGraph) -> Result<(), GraphError> {
    let class_exists = |id: ClassId| (id.0 as usize) < graph.classes.len();
    let node_exists = |id: NodeId| (id.0 as usize) < graph.nodes.len();

    for root in &graph.roots {
        if !node_exists(*root) {
            return Err(GraphError::InvalidNodeId(*root));
        }
    }

    for (class_index, descriptor) in graph.classes.iter().enumerate() {
        let is_proxy =
            descriptor.name == "<java-proxy-class>" || !descriptor.proxy_interfaces.is_empty();
        if is_proxy
            && (descriptor.name != "<java-proxy-class>"
                || descriptor.serial_version_uid != 0
                || descriptor.flags != 0x02
                || !descriptor.fields.is_empty())
        {
            return Err(GraphError::InvalidProxyClassDescriptor);
        }

        if descriptor.fields.iter().any(|field| !valid_field_descriptor(field)) {
            return Err(GraphError::InvalidClassFieldDescriptor(
                ClassId(class_index as u32),
            ));
        }
        if let Some(parent) = descriptor.superclass {
            if !class_exists(parent) {
                return Err(GraphError::InvalidClassId(parent));
            }
        }
        for annotation in &descriptor.annotations {
            if let CustomData::Value(id) = annotation {
                if !node_exists(*id) {
                    return Err(GraphError::InvalidNodeId(*id));
                }
            }
        }
    }

    // Each descriptor has at most one superclass edge. A three-state walk
    // validates every chain in O(classes) time and catches cycles even when
    // no object node happens to reference the cyclic descriptors.
    let mut class_state = vec![0u8; graph.classes.len()];
    for start in 0..graph.classes.len() {
        let mut current = Some(start);
        while let Some(index) = current {
            match class_state[index] {
                1 => return Err(GraphError::CyclicClassDescriptorHierarchy),
                2 => break,
                _ => {}
            }
            class_state[index] = 1;
            current = graph.classes[index]
                .superclass
                .map(|parent| parent.0 as usize);
        }

        let mut current = Some(start);
        while let Some(index) = current {
            if class_state[index] == 2 {
                break;
            }
            class_state[index] = 2;
            current = graph.classes[index]
                .superclass
                .map(|parent| parent.0 as usize);
        }
    }

    for node in &graph.nodes {
        match node {
            ValueNode::String(_) => {}
            ValueNode::Enum { class, .. } => {
                let descriptor = graph
                    .class(*class)
                    .ok_or(GraphError::InvalidClassId(*class))?;
                if descriptor.flags != 0x12 || !descriptor.fields.is_empty() {
                    return Err(GraphError::InvalidEnumClassDescriptor(*class));
                }
            }
            ValueNode::Class(class) => {
                if !class_exists(*class) {
                    return Err(GraphError::InvalidClassId(*class));
                }
            }
            ValueNode::Array { class, elements } => {
                let descriptor = graph
                    .class(*class)
                    .ok_or(GraphError::InvalidClassId(*class))?;
                let Some(component) = array_component_type(&descriptor.name, true) else {
                    return Err(GraphError::InvalidArrayClassDescriptor(*class));
                };

                match (component, elements) {
                    (
                        code @ (b'B' | b'C' | b'D' | b'F' | b'I' | b'J' | b'S' | b'Z'),
                        ArrayElements::Primitive(values),
                    ) => {
                        for (element_index, value) in values.iter().enumerate() {
                            if !primitive_value_matches(code, value) {
                                return Err(GraphError::InvalidArrayElementValue {
                                    class: *class,
                                    element_index,
                                });
                            }
                        }
                    }
                    (b'L' | b'[', ArrayElements::References(values)) => {
                        for id in values.iter().flatten() {
                            if !node_exists(*id) {
                                return Err(GraphError::InvalidNodeId(*id));
                            }
                        }
                    }
                    _ => return Err(GraphError::InvalidArrayClassDescriptor(*class)),
                }
            }
            ValueNode::Object { class_data } => {
                let Some(leaf) = class_data.last() else {
                    return Err(GraphError::EmptyObjectClassData);
                };

                // Java writes class data from the oldest serializable superclass
                // to the concrete class. It must include the complete descriptor
                // chain; otherwise the stream is truncated or its field blocks
                // are attributed to the wrong class.
                let mut expected_class = Some(leaf.class);
                for data in class_data.iter().rev() {
                    if expected_class != Some(data.class) {
                        return Err(GraphError::InvalidObjectClassDataHierarchy);
                    }
                    let descriptor = graph
                        .class(data.class)
                        .ok_or(GraphError::InvalidClassId(data.class))?;
                    expected_class = descriptor.superclass;
                }
                if expected_class.is_some() {
                    return Err(GraphError::InvalidObjectClassDataHierarchy);
                }

                for data in class_data {
                    if !class_exists(data.class) {
                        return Err(GraphError::InvalidClassId(data.class));
                    }
                    let descriptor = graph
                        .class(data.class)
                        .ok_or(GraphError::InvalidClassId(data.class))?;
                    if descriptor.fields.len() != data.fields.len() {
                        return Err(GraphError::InvalidObjectFieldValue {
                            class: data.class,
                            field_index: data.fields.len().min(descriptor.fields.len()),
                        });
                    }
                    for (field_index, (field, value)) in
                        descriptor.fields.iter().zip(&data.fields).enumerate()
                    {
                        if !field_value_matches(field.type_code, value) {
                            return Err(GraphError::InvalidObjectFieldValue {
                                class: data.class,
                                field_index,
                            });
                        }
                        if let FieldValue::Reference(Some(id)) = value {
                            if !node_exists(*id) {
                                return Err(GraphError::InvalidNodeId(*id));
                            }
                        }
                    }
                    for custom in &data.custom_data {
                        if let CustomData::Value(id) = custom {
                            if !node_exists(*id) {
                                return Err(GraphError::InvalidNodeId(*id));
                            }
                        }
                    }
                }
            }
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn class(name: &str, fields: &[&str]) -> ClassDescriptor {
        ClassDescriptor {
            name: name.into(),
            serial_version_uid: 1,
            flags: 2,
            fields: fields
                .iter()
                .map(|name| ClassField {
                    name: (*name).into(),
                    type_code: b'L',
                    signature: Some("Ljava/lang/Object;".into()),
                })
                .collect(),
            proxy_interfaces: vec![],
            annotations: vec![],
            superclass: None,
        }
    }

    #[test]
    fn arena_represents_self_references_and_cycles() {
        let mut builder = GraphBuilder::new();
        let class_id = builder.add_class(class("example.Node", &["next"])).unwrap();
        let node_id = builder.reserve_node().unwrap();
        builder
            .define_node(
                node_id,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: class_id,
                        fields: vec![FieldValue::Reference(Some(node_id))],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();
        builder.add_root(node_id).unwrap();

        let graph = builder.finish().unwrap();
        let Some(ValueNode::Object { class_data }) = graph.node(node_id) else {
            panic!("expected object node");
        };
        assert_eq!(class_data[0].fields, [FieldValue::Reference(Some(node_id))]);
    }

    #[test]
    fn arena_preserves_shared_references() {
        let mut builder = GraphBuilder::new();
        let class_id = builder
            .add_class(class("example.Pair", &["left", "right"]))
            .unwrap();
        let text_id = builder.reserve_node().unwrap();
        let pair_id = builder.reserve_node().unwrap();

        builder
            .define_node(text_id, ValueNode::String("shared".into()))
            .unwrap();
        builder
            .define_node(
                pair_id,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: class_id,
                        fields: vec![
                            FieldValue::Reference(Some(text_id)),
                            FieldValue::Reference(Some(text_id)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();
        builder.add_root(pair_id).unwrap();

        let graph = builder.finish().unwrap();
        let Some(ValueNode::Object { class_data }) = graph.node(pair_id) else {
            panic!("expected object node");
        };
        assert_eq!(class_data[0].fields[0], class_data[0].fields[1]);
    }

    fn object_with_class_data(
        class_data: Vec<ClassData>,
    ) -> Result<ObjectGraph, GraphError> {
        let mut builder = GraphBuilder::new();
        let parent = builder.add_class(class("example.Parent", &[]))?;
        builder.add_class(ClassDescriptor {
            superclass: Some(parent),
            ..class("example.Child", &[])
        })?;

        let node = builder.reserve_node()?;
        builder.define_node(node, ValueNode::Object { class_data })?;
        builder.add_root(node)?;
        builder.finish()
    }

    fn class_data(class: ClassId) -> ClassData {
        ClassData {
            class,
            fields: Vec::new(),
            custom_data: Vec::new(),
        }
    }

    #[test]
    fn object_class_data_requires_a_nonempty_complete_superclass_chain() {
        assert_eq!(
            object_with_class_data(Vec::new()),
            Err(GraphError::EmptyObjectClassData)
        );

        // The leaf is child (ClassId 1), whose superclass is parent (ClassId 0).
        assert_eq!(
            object_with_class_data(vec![class_data(ClassId(1))]),
            Err(GraphError::InvalidObjectClassDataHierarchy)
        );
        assert_eq!(
            object_with_class_data(vec![class_data(ClassId(1)), class_data(ClassId(0))]),
            Err(GraphError::InvalidObjectClassDataHierarchy)
        );
        let graph = object_with_class_data(vec![class_data(ClassId(0)), class_data(ClassId(1))])
        .unwrap();
        let encoded = crate::encode_objects(&graph, crate::DecodeLimits::default()).unwrap();
        let decoded = crate::decode_objects(&encoded, crate::DecodeLimits::default()).unwrap();
        let Some(ValueNode::Object { class_data }) = decoded.node(decoded.roots()[0]) else {
            panic!("expected object");
        };
        let hierarchy: Vec<_> = class_data
            .iter()
            .map(|data| decoded.class(data.class).unwrap().name.as_str())
            .collect();
        assert_eq!(hierarchy, ["example.Parent", "example.Child"]);
    }

    #[test]
    fn proxy_class_descriptors_require_canonical_wire_metadata() {
        let invalid_descriptors = [
            ClassDescriptor {
                name: "example.Proxy".into(),
                serial_version_uid: 0,
                flags: 0x02,
                fields: Vec::new(),
                proxy_interfaces: vec!["java.io.Serializable".into()],
                annotations: Vec::new(),
                superclass: None,
            },
            ClassDescriptor {
                name: "<java-proxy-class>".into(),
                serial_version_uid: 1,
                flags: 0x02,
                fields: Vec::new(),
                proxy_interfaces: vec!["java.io.Serializable".into()],
                annotations: Vec::new(),
                superclass: None,
            },
            ClassDescriptor {
                name: "<java-proxy-class>".into(),
                serial_version_uid: 0,
                flags: 0x02,
                fields: vec![ClassField {
                    name: "value".into(),
                    type_code: b'I',
                    signature: None,
                }],
                proxy_interfaces: vec!["java.io.Serializable".into()],
                annotations: Vec::new(),
                superclass: None,
            },
        ];

        for descriptor in invalid_descriptors {
            let mut builder = GraphBuilder::new();
            builder.add_class(descriptor).unwrap();
            assert_eq!(
                builder.finish(),
                Err(GraphError::InvalidProxyClassDescriptor)
            );
        }
    }

    #[test]
    fn canonical_proxy_class_descriptor_round_trips() {
        let mut builder = GraphBuilder::new();
        let class = builder
            .add_class(ClassDescriptor {
                name: "<java-proxy-class>".into(),
                serial_version_uid: 0,
                flags: 0x02,
                fields: Vec::new(),
                proxy_interfaces: vec![
                    "java.io.Serializable".into(),
                    "java.lang.Runnable".into(),
                ],
                annotations: Vec::new(),
                superclass: None,
            })
            .unwrap();
        let node = builder.reserve_node().unwrap();
        builder.define_node(node, ValueNode::Class(class)).unwrap();
        builder.add_root(node).unwrap();

        let graph = builder.finish().unwrap();
        let encoded = crate::encode_objects(&graph, crate::DecodeLimits::default()).unwrap();
        let decoded = crate::decode_objects(&encoded, crate::DecodeLimits::default()).unwrap();
        let descriptor = decoded.class(ClassId(0)).unwrap();

        assert_eq!(descriptor.name, "<java-proxy-class>");
        assert_eq!(descriptor.serial_version_uid, 0);
        assert_eq!(descriptor.flags, 0x02);
        assert!(descriptor.fields.is_empty());
        assert_eq!(
            descriptor.proxy_interfaces,
            ["java.io.Serializable", "java.lang.Runnable"]
        );
    }

    #[test]
    fn class_descriptor_cycles_are_rejected_even_without_object_nodes() {
        let mut builder = GraphBuilder::new();
        let first = builder.reserve_class().unwrap();
        let second = builder.reserve_class().unwrap();
        builder
            .define_class(
                first,
                ClassDescriptor {
                    superclass: Some(second),
                    ..class("example.First", &[])
                },
            )
            .unwrap();
        builder
            .define_class(
                second,
                ClassDescriptor {
                    superclass: Some(first),
                    ..class("example.Second", &[])
                },
            )
            .unwrap();
        let node = builder.reserve_node().unwrap();
        builder.define_node(node, ValueNode::Class(first)).unwrap();
        builder.add_root(node).unwrap();

        assert_eq!(
            builder.finish(),
            Err(GraphError::CyclicClassDescriptorHierarchy)
        );
    }

    #[test]
    fn self_referential_class_descriptor_is_rejected() {
        let mut builder = GraphBuilder::new();
        let class_id = builder.reserve_class().unwrap();
        builder
            .define_class(
                class_id,
                ClassDescriptor {
                    superclass: Some(class_id),
                    ..class("example.SelfReferential", &[])
                },
            )
            .unwrap();
        let node = builder.reserve_node().unwrap();
        builder.define_node(node, ValueNode::Class(class_id)).unwrap();
        builder.add_root(node).unwrap();

        assert_eq!(
            builder.finish(),
            Err(GraphError::CyclicClassDescriptorHierarchy)
        );
    }

    #[test]
    fn enum_nodes_require_canonical_java_enum_descriptors() {
        let invalid = [
            ClassDescriptor {
                name: "example.Color".into(),
                serial_version_uid: 0,
                flags: 0x02,
                fields: Vec::new(),
                proxy_interfaces: Vec::new(),
                annotations: Vec::new(),
                superclass: None,
            },
            ClassDescriptor {
                name: "example.Color".into(),
                serial_version_uid: 0,
                flags: 0x12,
                fields: vec![ClassField {
                    name: "value".into(),
                    type_code: b'I',
                    signature: None,
                }],
                proxy_interfaces: Vec::new(),
                annotations: Vec::new(),
                superclass: None,
            },
        ];

        for descriptor in invalid {
            let mut builder = GraphBuilder::new();
            let class = builder.add_class(descriptor).unwrap();
            let node = builder.reserve_node().unwrap();
            builder
                .define_node(
                    node,
                    ValueNode::Enum {
                        class,
                        constant: JavaString::from("RED"),
                    },
                )
                .unwrap();
            builder.add_root(node).unwrap();
            assert_eq!(
                builder.finish(),
                Err(GraphError::InvalidEnumClassDescriptor(class))
            );
        }
    }

    #[test]
    fn enum_descriptors_allow_xmage_schema_uids() {
        let mut builder = GraphBuilder::new();
        let class = builder
            .add_class(ClassDescriptor {
                name: "org.xmage.client.callback.ClientCallbackMethod".into(),
                serial_version_uid: 1,
                flags: 0x12,
                fields: Vec::new(),
                proxy_interfaces: Vec::new(),
                annotations: Vec::new(),
                superclass: None,
            })
            .unwrap();
        let node = builder.reserve_node().unwrap();
        builder
            .define_node(
                node,
                ValueNode::Enum {
                    class,
                    constant: JavaString::from("GAME_SELECT"),
                },
            )
            .unwrap();
        builder.add_root(node).unwrap();
        assert!(builder.finish().is_ok());
    }

    #[test]
    fn canonical_enum_node_round_trips() {
        let mut builder = GraphBuilder::new();
        let enum_class = builder
            .add_class(ClassDescriptor {
                name: "example.Color".into(),
                serial_version_uid: 0,
                flags: 0x12,
                fields: Vec::new(),
                proxy_interfaces: Vec::new(),
                annotations: Vec::new(),
                superclass: None,
            })
            .unwrap();
        let node = builder.reserve_node().unwrap();
        builder
            .define_node(
                node,
                ValueNode::Enum {
                    class: enum_class,
                    constant: JavaString::from("RED"),
                },
            )
            .unwrap();
        builder.add_root(node).unwrap();

        let graph = builder.finish().unwrap();
        let bytes = crate::encode_objects(&graph, crate::DecodeLimits::default()).unwrap();
        let decoded = crate::decode_objects(&bytes, crate::DecodeLimits::default()).unwrap();
        let Some(ValueNode::Enum { class, constant }) = decoded.node(decoded.roots()[0]) else {
            panic!("expected enum node");
        };
        assert_eq!(decoded.class(*class).unwrap().serial_version_uid, 0);
        assert_eq!(decoded.class(*class).unwrap().flags, 0x12);
        assert_eq!(constant.try_to_string().as_deref(), Some("RED"));
    }

    #[test]
    fn arrays_require_a_valid_descriptor_and_matching_element_layout() {
        fn array_graph(
            name: &str,
            elements: ArrayElements,
        ) -> Result<ObjectGraph, GraphError> {
            let mut builder = GraphBuilder::new();
            let class = builder.add_class(ClassDescriptor {
                name: name.into(),
                serial_version_uid: 0,
                flags: 0x02,
                fields: Vec::new(),
                proxy_interfaces: Vec::new(),
                annotations: Vec::new(),
                superclass: None,
            })?;
            let node = builder.reserve_node()?;
            builder.define_node(node, ValueNode::Array { class, elements })?;
            builder.add_root(node)?;
            builder.finish()
        }

        assert_eq!(
            array_graph("example.NotArray", ArrayElements::References(Vec::new())),
            Err(GraphError::InvalidArrayClassDescriptor(ClassId(0)))
        );
        assert_eq!(
            array_graph("[I", ArrayElements::References(Vec::new())),
            Err(GraphError::InvalidArrayClassDescriptor(ClassId(0)))
        );
        assert_eq!(
            array_graph("[Ljava/lang/Object;", ArrayElements::Primitive(Vec::new())),
            Err(GraphError::InvalidArrayClassDescriptor(ClassId(0)))
        );
        assert_eq!(
            array_graph("[L", ArrayElements::References(Vec::new())),
            Err(GraphError::InvalidArrayClassDescriptor(ClassId(0)))
        );
        assert_eq!(
            array_graph("[V", ArrayElements::Primitive(Vec::new())),
            Err(GraphError::InvalidArrayClassDescriptor(ClassId(0)))
        );
        let too_many_dimensions = format!("{}I", "[".repeat(256));
        let mut builder = GraphBuilder::new();
        let class = builder.add_class(ClassDescriptor {
            name: too_many_dimensions,
            serial_version_uid: 0,
            flags: 0x02,
            fields: Vec::new(),
            proxy_interfaces: Vec::new(),
            annotations: Vec::new(),
            superclass: None,
        }).unwrap();
        let node = builder.reserve_node().unwrap();
        builder.define_node(node, ValueNode::Array {
            class,
            elements: ArrayElements::References(Vec::new()),
        }).unwrap();
        builder.add_root(node).unwrap();
        assert_eq!(
            builder.finish(),
            Err(GraphError::InvalidArrayClassDescriptor(ClassId(0)))
        );
        for name in ["[Ljava..Object;", "[L.java.lang.Object;", "[Ljava/lang/Object;"] {
            assert_eq!(
                array_graph(name, ArrayElements::References(Vec::new())),
                Err(GraphError::InvalidArrayClassDescriptor(ClassId(0)))
            );
        }
        assert_eq!(
            array_graph(
                "[I",
                ArrayElements::Primitive(vec![
                    PrimitiveValue::Int(1),
                    PrimitiveValue::Byte(2),
                ]),
            ),
            Err(GraphError::InvalidArrayElementValue {
                class: ClassId(0),
                element_index: 1,
            })
        );

        let object_array = array_graph(
            "[Ljava.lang.Object;",
            ArrayElements::References(Vec::new()),
        )
        .unwrap();
        assert!(crate::encode_objects(&object_array, crate::DecodeLimits::default()).is_ok());
        let nested_object_array = array_graph(
            "[[Ljava.lang.Object;",
            ArrayElements::References(Vec::new()),
        )
        .unwrap();
        assert!(crate::encode_objects(&nested_object_array, crate::DecodeLimits::default()).is_ok());

        let graph = array_graph(
            "[I",
            ArrayElements::Primitive(vec![PrimitiveValue::Int(1), PrimitiveValue::Int(2)]),
        )
        .unwrap();
        let encoded = crate::encode_objects(&graph, crate::DecodeLimits::default()).unwrap();
        let decoded = crate::decode_objects(&encoded, crate::DecodeLimits::default()).unwrap();
        assert!(matches!(
            decoded.node(decoded.roots()[0]),
            Some(ValueNode::Array {
                elements: ArrayElements::Primitive(values),
                ..
            }) if values == &[PrimitiveValue::Int(1), PrimitiveValue::Int(2)]
        ));
    }

    #[test]
    fn class_field_descriptors_require_supported_codes_and_matching_signatures() {
        let invalid_fields = [
            ClassField {
                name: "unknown".into(),
                type_code: b'X',
                signature: None,
            },
            ClassField {
                name: "missingSignature".into(),
                type_code: b'L',
                signature: None,
            },
            ClassField {
                name: "primitiveSignature".into(),
                type_code: b'I',
                signature: Some("Ljava/lang/Object;".into()),
            },
        ];

        for field in invalid_fields {
            let mut builder = GraphBuilder::new();
            builder
                .add_class(ClassDescriptor {
                    fields: vec![field],
                    ..class("example.Invalid", &[])
                })
                .unwrap();
            assert!(matches!(
                builder.finish(),
                Err(GraphError::InvalidClassFieldDescriptor(_))
            ));
        }
    }

    #[test]
    fn field_signatures_must_match_the_declared_type_code() {
        let invalid_fields = [
            ClassField {
                name: "objectWithArraySignature".into(),
                type_code: b'L',
                signature: Some("[I".into()),
            },
            ClassField {
                name: "arrayWithObjectSignature".into(),
                type_code: b'[',
                signature: Some("Ljava/lang/String;".into()),
            },
            ClassField {
                name: "emptyObjectName".into(),
                type_code: b'L',
                signature: Some("L;".into()),
            },
            ClassField {
                name: "dottedObjectName".into(),
                type_code: b'L',
                signature: Some("Ldemo.Node;".into()),
            },
            ClassField {
                name: "emptyPackageSegment".into(),
                type_code: b'L',
                signature: Some("Ldemo//Node;".into()),
            },
            ClassField {
                name: "leadingPackageSeparator".into(),
                type_code: b'L',
                signature: Some("L/demo/Node;".into()),
            },
            ClassField {
                name: "trailingPackageSeparator".into(),
                type_code: b'L',
                signature: Some("Ldemo/Node/;".into()),
            },
            ClassField {
                name: "voidArray".into(),
                type_code: b'[',
                signature: Some("[V".into()),
            },
            ClassField {
                name: "unterminatedObject".into(),
                type_code: b'[',
                signature: Some("[Ljava/lang/String".into()),
            },
        ];

        for field in invalid_fields {
            let mut builder = GraphBuilder::new();
            builder
                .add_class(ClassDescriptor {
                    fields: vec![field],
                    ..class("example.InvalidSignature", &[])
                })
                .unwrap();
            assert!(matches!(
                builder.finish(),
                Err(GraphError::InvalidClassFieldDescriptor(_))
            ));
        }

        for (type_code, signature) in [
            (b'L', "Ljava/lang/String;"),
            (b'[', "[I"),
            (b'[', "[[Ljava/lang/String;"),
        ] {
            let mut builder = GraphBuilder::new();
            builder
                .add_class(ClassDescriptor {
                    fields: vec![ClassField {
                        name: "valid".into(),
                        type_code,
                        signature: Some(signature.into()),
                    }],
                    ..class("example.ValidSignature", &[])
                })
                .unwrap();
            assert!(builder.finish().is_ok());
        }
    }

    #[test]
    fn object_field_values_must_match_descriptor_type_codes() {
        let mut builder = GraphBuilder::new();
        let class_id = builder
            .add_class(ClassDescriptor {
                fields: vec![ClassField {
                    name: "count".into(),
                    type_code: b'I',
                    signature: None,
                }],
                ..class("example.Value", &[])
            })
            .unwrap();
        let node = builder.reserve_node().unwrap();
        builder
            .define_node(
                node,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: class_id,
                        fields: vec![FieldValue::Reference(None)],
                        custom_data: Vec::new(),
                    }],
                },
            )
            .unwrap();
        builder.add_root(node).unwrap();

        assert_eq!(
            builder.finish(),
            Err(GraphError::InvalidObjectFieldValue {
                class: class_id,
                field_index: 0,
            })
        );
    }

    #[test]
    fn class_descriptors_allow_forward_superclass_references() {
        let mut builder = GraphBuilder::new();
        let child = builder.reserve_class().unwrap();
        let parent = builder.reserve_class().unwrap();

        builder
            .define_class(
                child,
                ClassDescriptor {
                    superclass: Some(parent),
                    ..class("example.Child", &[])
                },
            )
            .unwrap();
        builder
            .define_class(parent, class("example.Parent", &[]))
            .unwrap();

        let graph = builder.finish().unwrap();
        assert_eq!(graph.class(child).unwrap().superclass, Some(parent));
        assert_eq!(graph.class(parent).unwrap().name, "example.Parent");
    }

    #[test]
    fn estimated_heap_bytes_include_arena_and_string_backing_allocations() {
        let mut builder = GraphBuilder::new();
        let node = builder.reserve_node().unwrap();
        builder
            .define_node(
                node,
                ValueNode::String(JavaString::from("retained graph payload".to_owned())),
            )
            .unwrap();
        builder.add_root(node).unwrap();

        let graph = builder.finish().unwrap();
        let arena_bytes = graph.nodes.capacity().saturating_mul(size_of::<ValueNode>())
            .saturating_add(graph.roots.capacity().saturating_mul(size_of::<NodeId>()));
        let string_bytes = match graph.node(node).unwrap() {
            ValueNode::String(value) => value.estimated_heap_bytes(),
            _ => unreachable!(),
        };

        assert!(string_bytes >= "retained graph payload".len() * size_of::<u16>());
        assert!(graph.estimated_heap_bytes() >= arena_bytes + string_bytes);

        let cloned = graph.clone();
        assert_eq!(cloned, graph);
        assert_eq!(cloned.estimated_heap_bytes(), estimate_graph_heap_bytes(&cloned));
    }

    #[test]
    fn undefined_reserved_class_descriptors_are_rejected() {
        let mut builder = GraphBuilder::new();
        let id = builder.reserve_class().unwrap();
        assert_eq!(builder.finish(), Err(GraphError::ClassNotDefined(id)));
    }

    #[test]
    fn undefined_reserved_nodes_are_rejected() {
        let mut builder = GraphBuilder::new();
        let id = builder.reserve_node().unwrap();
        assert_eq!(builder.finish(), Err(GraphError::NodeNotDefined(id)));
    }
}
