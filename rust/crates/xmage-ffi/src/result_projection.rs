//! Bounded JSON projection for Java RPC result graphs.
//!
//! Projection happens only at the Swift FFI boundary. The network core retains
//! the lossless arena graph; repeated/cyclic references are represented by
//! $id/$ref markers so projection never duplicates shared object subtrees.

use std::collections::HashSet;

use serde_json::{Number, Value, json};
use xmage_client_core::java_serialization::{
    ArrayElements, ClassData, CustomData, FieldValue, JavaString, NodeId, ObjectGraph,
    PrimitiveValue, ValueNode,
};
use xmage_client_core::RpcResponse;

const MAX_DEPTH: usize = 48;
const MAX_ITEMS: usize = 10_000;
const MAX_TEXT_BYTES: usize = 512 * 1024;
const MAX_BLOCK_BYTES: usize = 256 * 1024;

#[derive(Default)]
struct ProjectionState {
    seen: HashSet<NodeId>,
    items: usize,
    text_bytes: usize,
    block_bytes: usize,
}

impl ProjectionState {
    fn take_item(&mut self) -> bool {
        if self.items >= MAX_ITEMS {
            return false;
        }
        self.items += 1;
        true
    }

    fn take_text(&mut self, bytes: usize) -> bool {
        if bytes > MAX_TEXT_BYTES.saturating_sub(self.text_bytes) {
            return false;
        }
        self.text_bytes += bytes;
        true
    }

    fn take_block(&mut self, bytes: usize) -> bool {
        if bytes > MAX_BLOCK_BYTES.saturating_sub(self.block_bytes) {
            return false;
        }
        self.block_bytes += bytes;
        true
    }
}

/// Project an RPC response without losing the underlying graph in the client
/// core. Strings and block data have aggregate budgets; deep or very large
/// graphs receive explicit truncation markers rather than unbounded recursion.
/// Project one arbitrary callback payload node with the same bounded,
/// reference-preserving representation used for RPC results.
pub(crate) fn project_graph_node(graph: &ObjectGraph, node: NodeId) -> Value {
    project_node(graph, node, &mut ProjectionState::default(), 0)
}

pub(crate) fn project_rpc_response(response: &RpcResponse) -> Value {
    let mut state = ProjectionState::default();
    let session_id = response
        .envelope
        .session_id
        .as_deref()
        .map(|value| bounded_text(value, &mut state))
        .unwrap_or(Value::Null);
    let result = response
        .result()
        .map(|node| project_node(&response.graph, node, &mut state, 0))
        .unwrap_or(Value::Null);
    let payload = response
        .payload()
        .map(|node| project_node(&response.graph, node, &mut state, 0))
        .unwrap_or(Value::Null);

    json!({
        "sessionId": session_id,
        "result": result,
        "payload": payload,
    })
}

fn project_node(
    graph: &ObjectGraph,
    node_id: NodeId,
    state: &mut ProjectionState,
    depth: usize,
) -> Value {
    if depth >= MAX_DEPTH {
        return truncated("max_depth");
    }
    if !state.take_item() {
        return truncated("max_items");
    }
    if !state.seen.insert(node_id) {
        return json!({ "$ref": node_id.0 });
    }

    let Some(node) = graph.node(node_id) else {
        return truncated("invalid_node");
    };
    let id = node_id.0;

    match node {
        ValueNode::String(value) => project_string(value, id, state),
        ValueNode::Enum { class, constant } => {
            let class_name = graph
                .class(*class)
                .map(|value| bounded_text(&value.name, state))
                .unwrap_or(Value::Null);
            let constant = project_java_string(constant, state);
            json!({
                "$id": id,
                "kind": "enum",
                "class": class_name,
                "value": constant,
            })
        }
        ValueNode::Object { class_data } => {
            let mut classes = Vec::with_capacity(class_data.len().min(16));
            for data in class_data {
                if !state.take_item() {
                    classes.push(truncated("max_items"));
                    break;
                }
                classes.push(project_class_data(graph, data, state, depth + 1));
            }
            json!({
                "$id": id,
                "kind": "object",
                "classes": classes,
            })
        }
        ValueNode::Array { class, elements } => {
            let class_name = graph
                .class(*class)
                .map(|value| bounded_text(&value.name, state))
                .unwrap_or(Value::Null);
            let element_count = match elements {
                ArrayElements::Primitive(values) => values.len(),
                ArrayElements::References(values) => values.len(),
            };
            let values = match elements {
                ArrayElements::Primitive(values) => values
                    .iter()
                    .take(MAX_ITEMS.saturating_sub(state.items))
                    .map(|value| {
                        state.take_item();
                        project_primitive(value)
                    })
                    .collect::<Vec<_>>(),
                ArrayElements::References(values) => values
                    .iter()
                    .take(MAX_ITEMS.saturating_sub(state.items))
                    .map(|value| match value {
                        Some(reference) => project_node(graph, *reference, state, depth + 1),
                        None => {
                            state.take_item();
                            Value::Null
                        }
                    })
                    .collect::<Vec<_>>(),
            };
            let truncated_tail = element_count > values.len();
            let mut object = serde_json::Map::new();
            object.insert("$id".to_owned(), json!(id));
            object.insert("kind".to_owned(), json!("array"));
            object.insert("class".to_owned(), class_name);
            object.insert("values".to_owned(), Value::Array(values));
            if truncated_tail {
                object.insert("truncated".to_owned(), json!("max_items"));
            }
            Value::Object(object)
        }
        ValueNode::Class(class) => json!({
            "$id": id,
            "kind": "class",
            "name": graph
                .class(*class)
                .map(|value| bounded_text(&value.name, state))
                .unwrap_or(Value::Null),
        }),
    }
}


fn project_class_data(
    graph: &ObjectGraph,
    data: &ClassData,
    state: &mut ProjectionState,
    depth: usize,
) -> Value {
    let descriptor = graph.class(data.class);
    let class_name = descriptor
        .map(|value| bounded_text(&value.name, state))
        .unwrap_or(Value::Null);
    let mut fields = Vec::with_capacity(data.fields.len().min(64));
    if let Some(descriptor) = descriptor {
        for (field, value) in descriptor.fields.iter().zip(&data.fields) {
            if !state.take_item() {
                fields.push(truncated("max_items"));
                break;
            }
            let value = match value {
                FieldValue::Primitive(value) => project_primitive(value),
                FieldValue::Reference(Some(reference)) => {
                    project_node(graph, *reference, state, depth + 1)
                }
                FieldValue::Reference(None) => Value::Null,
            };
            fields.push(json!({
                "name": bounded_text(&field.name, state),
                "type": char::from(field.type_code).to_string(),
                "signature": field
                    .signature
                    .as_deref()
                    .map(|value| bounded_text(value, state))
                    .unwrap_or(Value::Null),
                "value": value,
            }));
        }
    }

    let mut custom_data = Vec::with_capacity(data.custom_data.len().min(64));
    for value in &data.custom_data {
        if !state.take_item() {
            custom_data.push(truncated("max_items"));
            break;
        }
        custom_data.push(project_custom_data(graph, value, state, depth + 1));
    }

    let descriptor_info = descriptor.map(|descriptor| {
        let mut proxy_interfaces = Vec::with_capacity(descriptor.proxy_interfaces.len().min(64));
        for interface in descriptor.proxy_interfaces.iter().take(64) {
            if !state.take_item() {
                proxy_interfaces.push(truncated("max_items"));
                break;
            }
            proxy_interfaces.push(bounded_text(interface, state));
        }
        let mut class_annotations = Vec::with_capacity(descriptor.annotations.len().min(16));
        for annotation in &descriptor.annotations {
            if !state.take_item() {
                class_annotations.push(truncated("max_items"));
                break;
            }
            class_annotations.push(project_custom_data(graph, annotation, state, depth + 1));
        }

        json!({
            "serialVersionUID": descriptor.serial_version_uid.to_string(),
            "flags": descriptor.flags,
            "proxyInterfaces": proxy_interfaces,
            "classAnnotations": class_annotations,
        })
    });

    json!({
        "class": class_name,
        "descriptor": descriptor_info,
        "fields": fields,
        "customData": custom_data,
    })
}

fn project_custom_data(
    graph: &ObjectGraph,
    value: &CustomData,
    state: &mut ProjectionState,
    depth: usize,
) -> Value {
    match value {
        CustomData::Null => Value::Null,
        CustomData::Value(node) => project_node(graph, *node, state, depth + 1),
        CustomData::Block(bytes) => {
            if !state.take_block(bytes.len()) {
                return truncated("max_block_bytes");
            }
            let mut hex = String::with_capacity(bytes.len().saturating_mul(2));
            for byte in bytes {
                use std::fmt::Write;
                let _ = write!(hex, "{byte:02x}");
            }
            json!({ "blockDataHex": hex })
        }
    }
}

fn project_string(value: &JavaString, id: u32, state: &mut ProjectionState) -> Value {
    let value = project_java_string(value, state);
    json!({
        "$id": id,
        "kind": "string",
        "value": value,
    })
}

fn project_java_string(value: &JavaString, state: &mut ProjectionState) -> Value {
    let units = value.as_utf16_units();
    if let Some(utf8_bytes) = utf8_len(units) {
        if !state.take_text(utf8_bytes) {
            return truncated("max_text_bytes");
        }
        return value
            .try_to_string()
            .map(Value::String)
            .unwrap_or_else(|| truncated("invalid_utf16"));
    }

    let byte_len = units.len().saturating_mul(4);
    if !state.take_text(byte_len) {
        return truncated("max_text_bytes");
    }
    let mut hex = String::with_capacity(byte_len);
    for unit in units {
        use std::fmt::Write;
        let _ = write!(hex, "{unit:04x}");
    }
    json!({ "utf16Hex": hex })
}

fn utf8_len(units: &[u16]) -> Option<usize> {
    let mut bytes = 0usize;
    let mut index = 0usize;
    while index < units.len() {
        let unit = units[index];
        let width = match unit {
            0x0000..=0x007f => 1,
            0x0080..=0x07ff => 2,
            0xd800..=0xdbff => {
                if !matches!(units.get(index + 1), Some(0xdc00..=0xdfff)) {
                    return None;
                }
                index += 1;
                4
            }
            0xdc00..=0xdfff => return None,
            _ => 3,
        };
        bytes = bytes.saturating_add(width);
        index += 1;
    }
    Some(bytes)
}

fn project_primitive(value: &PrimitiveValue) -> Value {
    match value {
        PrimitiveValue::Boolean(value) => json!({ "type": "boolean", "value": value }),
        PrimitiveValue::Byte(value) => json!({ "type": "byte", "value": value }),
        PrimitiveValue::Char(value) => json!({ "type": "char", "utf16CodeUnit": value }),
        PrimitiveValue::Short(value) => json!({ "type": "short", "value": value }),
        PrimitiveValue::Int(value) => json!({ "type": "int", "value": value }),
        PrimitiveValue::Long(value) => {
            json!({ "type": "long", "value": value.to_string() })
        }
        PrimitiveValue::Float(value) => json!({
            "type": "float",
            "value": Number::from_f64(f64::from(*value))
                .map(Value::Number)
                .unwrap_or_else(|| json!(value.to_string())),
        }),
        PrimitiveValue::Double(value) => json!({
            "type": "double",
            "value": Number::from_f64(*value)
                .map(Value::Number)
                .unwrap_or_else(|| json!(value.to_string())),
        }),
    }
}

fn bounded_text(value: &str, state: &mut ProjectionState) -> Value {
    if state.take_text(value.len()) {
        Value::String(value.to_owned())
    } else {
        truncated("max_text_bytes")
    }
}

fn truncated(reason: &str) -> Value {
    json!({ "$truncated": reason })
}

#[cfg(test)]
mod tests {
    use super::*;
    use xmage_client_core::java_serialization::{
        ArrayElements, ClassDescriptor, ClassField, GraphBuilder,
    };
    use xmage_client_core::jboss_remoting::InvocationResponseView;

    #[test]
    fn projects_shared_and_cyclic_references_without_recursion() {
        let mut builder = GraphBuilder::new();
        let class = builder
            .add_class(ClassDescriptor {
                name: "demo.Node".to_owned(),
                serial_version_uid: 1,
                flags: 2,
                fields: vec![ClassField {
                    name: "next".to_owned(),
                    type_code: b'L',
                    signature: Some("Ldemo/Node;".to_owned()),
                }],
                proxy_interfaces: Vec::new(),
                annotations: vec![CustomData::Block(vec![0xde, 0xad])],
                superclass: None,
            })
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
        let graph = builder.finish().unwrap();

        let mut state = ProjectionState::default();
        let projected = project_node(&graph, node, &mut state, 0);
        assert_eq!(projected["kind"], "object");
        assert_eq!(projected["classes"][0]["class"], "demo.Node");
        assert_eq!(
            projected["classes"][0]["descriptor"]["classAnnotations"][0]["blockDataHex"],
            "dead"
        );
        assert_eq!(projected["classes"][0]["fields"][0]["value"]["$ref"], node.0);
    }

    #[test]
    fn projects_a_single_root_for_unknown_callback_payloads() {
        let mut builder = GraphBuilder::new();
        let node = builder.reserve_node().unwrap();
        builder
            .define_node(node, ValueNode::String(JavaString::from("future callback payload")))
            .unwrap();
        builder.add_root(node).unwrap();
        let graph = builder.finish().unwrap();

        let value = project_graph_node(&graph, node);
        assert_eq!(value["kind"], "string");
        assert_eq!(value["value"], "future callback payload");
    }

    #[test]
    fn preserves_primitive_types_and_long_precision() {
        assert_eq!(project_primitive(&PrimitiveValue::Boolean(false))["value"], false);
        assert_eq!(project_primitive(&PrimitiveValue::Long(i64::MAX))["value"], i64::MAX.to_string());
        assert_eq!(project_primitive(&PrimitiveValue::Char(0xd800))["utf16CodeUnit"], 0xd800);
    }

    #[test]
    fn output_budgets_truncate_large_values_explicitly() {
        let mut text_state = ProjectionState {
            text_bytes: MAX_TEXT_BYTES,
            ..ProjectionState::default()
        };
        let text = JavaString::from("too large");
        assert_eq!(
            project_java_string(&text, &mut text_state)["$truncated"],
            "max_text_bytes"
        );

        let mut block_state = ProjectionState {
            block_bytes: MAX_BLOCK_BYTES,
            ..ProjectionState::default()
        };
        assert_eq!(
            project_custom_data(
                &ObjectGraph::default(),
                &CustomData::Block(vec![1]),
                &mut block_state,
                0,
            )["$truncated"],
            "max_block_bytes"
        );
    }

    #[test]
    fn max_depth_is_reported_instead_of_recursing_forever() {
        let graph = ObjectGraph::default();
        let mut state = ProjectionState::default();
        assert_eq!(
            project_node(&graph, NodeId(0), &mut state, MAX_DEPTH)["$truncated"],
            "max_depth"
        );
    }

    #[test]
    fn projects_full_response_envelope_and_preserves_false_booleans() {
        let mut builder = GraphBuilder::new();
        let class = builder
            .add_class(ClassDescriptor {
                name: "java.lang.Boolean".to_owned(),
                serial_version_uid: 1,
                flags: 2,
                fields: vec![ClassField {
                    name: "value".to_owned(),
                    type_code: b'Z',
                    signature: None,
                }],
                proxy_interfaces: Vec::new(),
                annotations: Vec::new(),
                superclass: None,
            })
            .unwrap();
        let node = builder.reserve_node().unwrap();
        builder
            .define_node(
                node,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class,
                        fields: vec![FieldValue::Primitive(PrimitiveValue::Boolean(false))],
                        custom_data: Vec::new(),
                    }],
                },
            )
            .unwrap();
        builder.add_root(node).unwrap();
        let graph = builder.finish().unwrap();
        let response = RpcResponse {
            graph,
            envelope: InvocationResponseView {
                session_id: Some("server-session".to_owned()),
                is_exception: false,
                result: Some(node),
                payload: None,
            },
        };

        let projected = project_rpc_response(&response);
        assert_eq!(projected["sessionId"], "server-session");
        assert_eq!(
            projected["result"]["classes"][0]["fields"][0]["value"]["type"],
            "boolean"
        );
        assert_eq!(
            projected["result"]["classes"][0]["fields"][0]["value"]["value"],
            false
        );
        assert!(projected["payload"].is_null());
    }

    #[test]
    fn primitive_arrays_stop_at_the_item_budget() {
        let mut builder = GraphBuilder::new();
        let array_class = builder
            .add_class(ClassDescriptor {
                name: "[I".to_owned(),
                serial_version_uid: 0,
                flags: 0,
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
                ValueNode::Array {
                    class: array_class,
                    elements: ArrayElements::Primitive(
                        (0..32).map(PrimitiveValue::Int).collect(),
                    ),
                },
            )
            .unwrap();
        builder.add_root(node).unwrap();
        let graph = builder.finish().unwrap();
        let mut state = ProjectionState {
            items: MAX_ITEMS - 3,
            ..ProjectionState::default()
        };

        let projected = project_node(&graph, node, &mut state, 0);
        assert_eq!(projected["values"].as_array().unwrap().len(), 2);
        assert_eq!(projected["truncated"], "max_items");
        assert_eq!(state.items, MAX_ITEMS);
    }

    #[test]
    fn invalid_utf16_strings_preserve_the_original_code_units() {
        let value = JavaString::from_utf16_units(vec![0xd800, 0x0041]);
        let mut state = ProjectionState::default();
        assert_eq!(
            project_java_string(&value, &mut state)["utf16Hex"],
            "d8000041"
        );
    }
}
