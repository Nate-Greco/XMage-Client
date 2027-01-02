//! Sanitize a live XMage callback capture into deterministic, decodable fixtures.
//!
//! Input files are one raw JBoss callback record each. UUID objects and UUID
//! strings are remapped consistently, account/host/chat identifiers are
//! replaced, and both Java streams are re-encoded around a rebuilt GZIP object.

use std::{
    collections::HashMap,
    env, fs,
    io::{Read, Write},
    path::PathBuf,
};

use bytes::Bytes;
use flate2::{Compression, read::GzDecoder, write::GzEncoder};
use uuid::Uuid;
use xmage_client_core::{
    callback_decode::decode_callback_invocation,
    java_serialization::{
        self, ArrayElements, ClassId, DecodeLimits, FieldValue, GraphBuilder, JavaString,
        NodeId, ObjectGraph, PrimitiveValue, ValueNode,
    },
    jboss_remoting::{CallbackRecord, decode_next_callback_record},
};

const UUID_CLASS: &str = "java.util.UUID";
const ZIPPED_OBJECT_CLASS: &str = "mage.remote.traffic.ZippedObjectImpl";
const SENSITIVE_TEXT: [&str; 2] = ["beta.xmage.today", "beta.xmage.todayxq"];

fn main() {
    if let Err(error) = run() {
        eprintln!("callback fixture sanitizer failed: {error}");
        std::process::exit(1);
    }
}

fn run() -> Result<(), String> {
    let arguments: Vec<_> = env::args_os().skip(1).collect();
    if arguments.len() != 2 {
        return Err(
            "usage: sanitize_captured_callbacks <input-directory> <output-directory>".into(),
        );
    }

    let input_dir = PathBuf::from(&arguments[0]);
    let output_dir = PathBuf::from(&arguments[1]);
    fs::create_dir_all(&output_dir).map_err(display_error)?;

    let mut inputs = fs::read_dir(&input_dir)
        .map_err(display_error)?
        .map(|entry| entry.map(|entry| entry.path()).map_err(display_error))
        .collect::<Result<Vec<_>, _>>()?;
    inputs.retain(|path| path.extension().is_some_and(|extension| extension == "bin"));
    inputs.sort();
    if inputs.is_empty() {
        return Err(format!("no .bin callback records found in {}", input_dir.display()));
    }

    let limits = DecodeLimits::default();
    let mut uuid_map = HashMap::new();
    let mut identity_map = HashMap::new();
    let mut hex_corpus = String::from(
        "# Sanitized server-captured XMage callbacks. One method=hex-record per line.\n",
    );
    let mut manifest = String::from("method\tbytes\tremapped_uuids\n");

    for input in inputs {
        let method = input
            .file_stem()
            .and_then(|name| name.to_str())
            .ok_or_else(|| format!("invalid fixture filename: {}", input.display()))?
            .to_owned();
        let raw = fs::read(&input).map_err(display_error)?;

        let CallbackRecord::Message {
            version,
            payload,
            decoded,
        } = decode_next_callback_record(&raw, limits)
            .map_err(|error| format!("{method}: outer callback decode: {error:?}"))?
        else {
            return Err(format!("{method}: expected a callback message record"));
        };
        if decoded.bytes_consumed != raw.len() {
            return Err(format!(
                "{method}: record decoder consumed {} of {} bytes",
                decoded.bytes_consumed,
                raw.len()
            ));
        }
        if version != 22 {
            return Err(format!("{method}: unexpected Remoting version {version}"));
        }

        let original_callback = decode_callback_invocation(
            decoded.graph.clone(),
            payload,
            Bytes::copy_from_slice(&raw),
            limits,
        )
        .map_err(|error| format!("{method}: callback decode: {error:?}"))?;
        if original_callback.envelope.method_name() != method
            || !original_callback.payload_was_compressed
        {
            return Err(format!("{method}: callback method or compressed payload mismatch"));
        }

        let zipped_node = find_object_with_class(&decoded.graph, ZIPPED_OBJECT_CLASS)?;
        let byte_array_node =
            reference_field(&decoded.graph, zipped_node, ZIPPED_OBJECT_CLASS, "data")?;
        let compressed = read_java_byte_array(&decoded.graph, byte_array_node)?;
        let mut inflater = GzDecoder::new(compressed.as_slice());
        let mut inflated = Vec::new();
        inflater.read_to_end(&mut inflated).map_err(display_error)?;

        let inner = java_serialization::decode_stream(&inflated, limits)
            .map_err(|error| format!("{method}: inner Java stream decode: {error:?}"))?;

        // Discover names from status text and user/player DTO fields before
        // rewriting anything. Sorting makes fixture aliases deterministic.
        let mut identities = Vec::new();
        collect_identity_candidates(&inner.graph, &mut identities);
        collect_identity_candidates(&decoded.graph, &mut identities);
        identities.sort();
        identities.dedup();
        for identity in identities {
            if !identity_map.contains_key(&identity) {
                let replacement = format!("Player{}", identity_map.len() + 1);
                identity_map.insert(identity, replacement);
            }
        }

        let inner_graph = sanitize_graph(&inner.graph, &mut uuid_map, &identity_map, None)?;
        let sanitized_inner = java_serialization::encode_stream(&inner_graph, &inner.items, limits)
            .map_err(|error| format!("{method}: inner Java stream encode: {error:?}"))?;

        let mut gzip_encoder = GzEncoder::new(Vec::new(), Compression::default());
        gzip_encoder.write_all(&sanitized_inner).map_err(display_error)?;
        let sanitized_compressed = gzip_encoder.finish().map_err(display_error)?;

        let outer_graph = sanitize_graph(
            &decoded.graph,
            &mut uuid_map,
            &identity_map,
            Some((byte_array_node, &sanitized_compressed)),
        )?;
        let encoded_outer =
            java_serialization::encode_stream(&outer_graph, &decoded.items, limits)
                .map_err(|error| format!("{method}: outer Java stream encode: {error:?}"))?;
        if encoded_outer.get(..4) != Some(&[0xac, 0xed, 0x00, 0x05]) {
            return Err(format!("{method}: invalid ObjectStream header from encoder"));
        }
        let sanitized_record = encoded_outer[4..].to_vec();
        verify_sanitized_record(
            &sanitized_record,
            &method,
            limits,
            &uuid_map,
            &identity_map,
        )?;

        fs::write(
            output_dir.join(format!("{method}.bin")),
            &sanitized_record,
        )
        .map_err(display_error)?;

        hex_corpus.push_str(&method);
        hex_corpus.push('=');
        for byte in &sanitized_record {
            use std::fmt::Write as _;
            write!(hex_corpus, "{byte:02x}").map_err(display_error)?;
        }
        hex_corpus.push('\n');

        use std::fmt::Write as _;
        writeln!(
            manifest,
            "{method}\t{}\t{}",
            sanitized_record.len(),
            uuid_map.len()
        )
        .map_err(display_error)?;

        println!(
            "Sanitized {method}: {} bytes; {} UUID identities remapped",
            sanitized_record.len(),
            uuid_map.len()
        );
    }

    fs::write(output_dir.join("captured_callbacks.hex"), hex_corpus)
        .map_err(display_error)?;
    fs::write(output_dir.join("manifest.tsv"), manifest).map_err(display_error)?;
    println!(
        "Wrote {} sanitized callback fixtures to {}",
        fs::read_dir(&output_dir).map_err(display_error)?.count() - 2,
        output_dir.display()
    );
    Ok(())
}

fn display_error(error: impl std::fmt::Display) -> String {
    error.to_string()
}

fn find_object_with_class(graph: &ObjectGraph, expected: &str) -> Result<NodeId, String> {
    graph
        .nodes()
        .iter()
        .enumerate()
        .find_map(|(index, node)| {
            let ValueNode::Object { class_data } = node else {
                return None;
            };
            class_data
                .iter()
                .any(|data| {
                    graph
                        .class(data.class)
                        .is_some_and(|descriptor| descriptor.name == expected)
                })
                .then_some(NodeId(index as u32))
        })
        .ok_or_else(|| format!("missing serialized {expected} object"))
}

fn reference_field(
    graph: &ObjectGraph,
    node: NodeId,
    expected_class: &str,
    field_name: &str,
) -> Result<NodeId, String> {
    let Some(ValueNode::Object { class_data }) = graph.node(node) else {
        return Err(format!("{expected_class} node is not an object"));
    };
    for data in class_data {
        let Some(descriptor) = graph.class(data.class) else {
            continue;
        };
        if descriptor.name != expected_class {
            continue;
        }
        let Some(index) = descriptor.fields.iter().position(|field| field.name == field_name)
        else {
            return Err(format!("missing field {expected_class}.{field_name}"));
        };
        return match data.fields.get(index).cloned() {
            Some(FieldValue::Reference(Some(value))) => Ok(value),
            _ => Err(format!("invalid reference field {expected_class}.{field_name}")),
        };
    }
    Err(format!("missing class data for {expected_class}"))
}

fn read_java_byte_array(graph: &ObjectGraph, node: NodeId) -> Result<Vec<u8>, String> {
    let Some(ValueNode::Array {
        class,
        elements: ArrayElements::Primitive(values),
    }) = graph.node(node)
    else {
        return Err("ZippedObjectImpl.data is not a primitive array".into());
    };
    if graph.class(*class).map(|descriptor| descriptor.name.as_str()) != Some("[B") {
        return Err("ZippedObjectImpl.data is not a Java byte array".into());
    }
    values
        .iter()
        .map(|value| match value {
            PrimitiveValue::Byte(value) => Ok(*value as u8),
            _ => Err("ZippedObjectImpl.data contains a non-byte element".into()),
        })
        .collect()
}

fn replacement_uuid(original: Uuid, mapping: &mut HashMap<Uuid, Uuid>) -> Uuid {
    if let Some(replacement) = mapping.get(&original) {
        return *replacement;
    }
    let next = mapping.len() as u128 + 1;
    let replacement = Uuid::from_u128(0x0000_0000_0000_4000_8000_0000_0000_0000 + next);
    mapping.insert(original, replacement);
    replacement
}

fn sanitize_text(
    value: &str,
    uuid_map: &mut HashMap<Uuid, Uuid>,
    identity_map: &HashMap<String, String>,
) -> String {
    let mut output = String::with_capacity(value.len());
    let mut offset = 0;
    while offset < value.len() {
        if offset + 36 <= value.len()
            && value.is_char_boundary(offset)
            && value.is_char_boundary(offset + 36)
        {
            if let Ok(original) = Uuid::parse_str(&value[offset..offset + 36]) {
                output.push_str(&replacement_uuid(original, uuid_map).to_string());
                offset += 36;
                continue;
            }
        }
        let character = value[offset..]
            .chars()
            .next()
            .expect("offset is before the end of the string");
        output.push(character);
        offset += character.len_utf8();
    }

    let mut replacements: Vec<_> = identity_map.iter().collect();
    replacements.sort_by_key(|(original, _)| std::cmp::Reverse(original.len()));
    for (original, replacement) in replacements {
        output = replace_identity(&output, original, replacement);
    }

    output
        .replace("beta.xmage.todayxq", "demo.xmage.localxq")
        .replace("beta.xmage.today", "demo.xmage.local")
}

fn replace_identity(value: &str, identity: &str, replacement: &str) -> String {
    let mut output = String::with_capacity(value.len());
    let mut previous_end = 0;
    for (start, _) in value.match_indices(identity) {
        let end = start + identity.len();
        let before_is_boundary = value[..start]
            .chars()
            .next_back()
            .is_none_or(|character| !character.is_alphanumeric());
        let after_is_boundary = value[end..]
            .chars()
            .next()
            .is_none_or(|character| !character.is_alphanumeric());
        if before_is_boundary && after_is_boundary {
            output.push_str(&value[previous_end..start]);
            output.push_str(replacement);
            previous_end = end;
        }
    }
    output.push_str(&value[previous_end..]);
    output
}

fn collect_identity_candidates(graph: &ObjectGraph, identities: &mut Vec<String>) {
    for node in graph.nodes() {
        match node {
            ValueNode::String(value) => {
                if let Some(value) = value.try_to_string() {
                    collect_identity_candidates_from_text(&value, identities);
                }
            }
            ValueNode::Object { class_data } => {
                for data in class_data {
                    let Some(descriptor) = graph.class(data.class) else {
                        continue;
                    };
                    let class_name = descriptor.name.to_ascii_lowercase();
                    let is_user_class = class_name.contains("player")
                        || class_name.contains("user")
                        || class_name.contains("account")
                        || class_name.contains("chatmessage");
                    if !is_user_class {
                        continue;
                    }

                    for (index, field) in descriptor.fields.iter().enumerate() {
                        let field_name = field.name.to_ascii_lowercase();
                        if !matches!(
                            field_name.as_str(),
                            "name" | "username" | "playername" | "accountname" | "loginname"
                        ) {
                            continue;
                        }
                        let Some(FieldValue::Reference(Some(node))) = data.fields.get(index) else {
                            continue;
                        };
                        if let Some(ValueNode::String(value)) = graph.node(*node)
                            && let Some(value) = value.try_to_string()
                            && !value.trim().is_empty()
                        {
                            identities.push(value);
                        }
                    }
                }
            }
            ValueNode::Enum { constant, .. } => {
                if let Some(value) = constant.try_to_string() {
                    collect_identity_candidates_from_text(&value, identities);
                }
            }
            ValueNode::Array { .. } | ValueNode::Class(_) => {}
        }
    }
}

fn collect_identity_candidates_from_text(value: &str, identities: &mut Vec<String>) {
    for token in value.split(|character: char| !character.is_ascii_alphanumeric()) {
        let generated = ["ci", "peer"].iter().any(|prefix| {
            token
                .strip_prefix(prefix)
                .is_some_and(|digits| !digits.is_empty() && digits.bytes().all(|byte| byte.is_ascii_digit()))
        });
        if generated {
            identities.push(token.to_owned());
        }
    }

    for suffix in [" has joined", " has reconnected", " has left XMage"] {
        if let Some(end) = value.find(suffix) {
            let before = &value[..end];
            let identity = before.rsplit('>').next().unwrap_or(before).trim();
            if !identity.is_empty() {
                identities.push(identity.to_owned());
            }
        }
    }

    if let Some(start) = value.find("Waiting for ") {
        let tail = &value[start + "Waiting for ".len()..];
        let identity = tail
            .rsplit_once('>')
            .map_or(tail, |(_, value)| value)
            .split("</")
            .next()
            .unwrap_or_default()
            .trim();
        if !identity.is_empty() {
            identities.push(identity.to_owned());
        }
    }
}

fn sanitize_graph(
    graph: &ObjectGraph,
    uuid_map: &mut HashMap<Uuid, Uuid>,
    identity_map: &HashMap<String, String>,
    byte_array_override: Option<(NodeId, &[u8])>,
) -> Result<ObjectGraph, String> {
    let mut builder = GraphBuilder::new();

    for _ in graph.classes() {
        builder.reserve_class().map_err(|error| format!("{error:?}"))?;
    }
    for (index, descriptor) in graph.classes().iter().enumerate() {
        builder
            .define_class(ClassId(index as u32), descriptor.clone())
            .map_err(|error| format!("{error:?}"))?;
    }
    for _ in graph.nodes() {
        builder.reserve_node().map_err(|error| format!("{error:?}"))?;
    }

    for (index, node) in graph.nodes().iter().enumerate() {
        let node_id = NodeId(index as u32);
        let mut sanitized = node.clone();

        if let Some((override_id, bytes)) = byte_array_override
            && node_id == override_id
        {
            let ValueNode::Array { class, .. } = node else {
                return Err("GZIP override target is not an array".into());
            };
            sanitized = ValueNode::Array {
                class: *class,
                elements: ArrayElements::Primitive(
                    bytes
                        .iter()
                        .map(|byte| PrimitiveValue::Byte(*byte as i8))
                        .collect(),
                ),
            };
        } else {
            match &mut sanitized {
                ValueNode::String(value) => {
                    if let Some(text) = value.try_to_string() {
                        *value = JavaString::from(sanitize_text(&text, uuid_map, identity_map));
                    }
                }
                ValueNode::Enum { constant, .. } => {
                    if let Some(text) = constant.try_to_string() {
                        *constant = JavaString::from(sanitize_text(&text, uuid_map, identity_map));
                    }
                }
                ValueNode::Object { class_data } => {
                    for data in class_data {
                        let Some(descriptor) = graph.class(data.class) else {
                            return Err(format!("missing Java descriptor for class {:?}", data.class));
                        };
                        if descriptor.name != UUID_CLASS {
                            continue;
                        }
                        let most_index = descriptor
                            .fields
                            .iter()
                            .position(|field| field.name == "mostSigBits")
                            .ok_or_else(|| "UUID.mostSigBits descriptor is missing".to_owned())?;
                        let least_index = descriptor
                            .fields
                            .iter()
                            .position(|field| field.name == "leastSigBits")
                            .ok_or_else(|| "UUID.leastSigBits descriptor is missing".to_owned())?;
                        let most = match data.fields.get(most_index).cloned() {
                            Some(FieldValue::Primitive(PrimitiveValue::Long(value))) => value as u64,
                            _ => return Err("UUID.mostSigBits is not a long".into()),
                        };
                        let least = match data.fields.get(least_index).cloned() {
                            Some(FieldValue::Primitive(PrimitiveValue::Long(value))) => value as u64,
                            _ => return Err("UUID.leastSigBits is not a long".into()),
                        };
                        let original = Uuid::from_u128(((most as u128) << 64) | least as u128);
                        let replacement = replacement_uuid(original, uuid_map).as_u128();
                        data.fields[most_index] = FieldValue::Primitive(PrimitiveValue::Long(
                            (replacement >> 64) as u64 as i64,
                        ));
                        data.fields[least_index] = FieldValue::Primitive(PrimitiveValue::Long(
                            replacement as u64 as i64,
                        ));
                    }
                }
                ValueNode::Array { .. } | ValueNode::Class(_) => {}
            }
        }

        builder
            .define_node(node_id, sanitized)
            .map_err(|error| format!("{error:?}"))?;
    }

    for root in graph.roots() {
        builder.add_root(*root).map_err(|error| format!("{error:?}"))?;
    }
    builder.finish().map_err(|error| format!("{error:?}"))
}

fn verify_sanitized_record(
    raw: &[u8],
    expected_method: &str,
    limits: DecodeLimits,
    uuid_map: &HashMap<Uuid, Uuid>,
    identity_map: &HashMap<String, String>,
) -> Result<(), String> {
    for marker in SENSITIVE_TEXT {
        if raw.windows(marker.len()).any(|window| window == marker.as_bytes()) {
            return Err(format!("sanitized record still contains sensitive marker {marker}"));
        }
    }

    let CallbackRecord::Message {
        payload,
        decoded,
        ..
    } = decode_next_callback_record(raw, limits)
        .map_err(|error| format!("sanitized record decode: {error:?}"))?
    else {
        return Err("sanitized record is not a callback message".into());
    };
    verify_graph_sanitized(&decoded.graph, uuid_map, identity_map)?;

    let callback = decode_callback_invocation(
        decoded.graph,
        payload,
        Bytes::copy_from_slice(raw),
        limits,
    )
    .map_err(|error| format!("sanitized callback decode: {error:?}"))?;
    if callback.envelope.method_name() != expected_method || !callback.payload_was_compressed {
        return Err(format!("sanitized callback validation failed for {expected_method}"));
    }
    verify_graph_sanitized(&callback.payload_graph, uuid_map, identity_map)?;
    Ok(())
}

fn verify_graph_sanitized(
    graph: &ObjectGraph,
    uuid_map: &HashMap<Uuid, Uuid>,
    identity_map: &HashMap<String, String>,
) -> Result<(), String> {
    for node in graph.nodes() {
        match node {
            ValueNode::String(value) => {
                if let Some(value) = value.try_to_string() {
                    verify_sanitized_text(&value, identity_map)?;
                }
            }
            ValueNode::Enum { constant, .. } => {
                if let Some(value) = constant.try_to_string() {
                    verify_sanitized_text(&value, identity_map)?;
                }
            }
            ValueNode::Object { class_data } => {
                for data in class_data {
                    let Some(descriptor) = graph.class(data.class) else {
                        continue;
                    };
                    if descriptor.name != UUID_CLASS {
                        continue;
                    }
                    let most_index = descriptor
                        .fields
                        .iter()
                        .position(|field| field.name == "mostSigBits")
                        .ok_or_else(|| "UUID.mostSigBits descriptor is missing".to_owned())?;
                    let least_index = descriptor
                        .fields
                        .iter()
                        .position(|field| field.name == "leastSigBits")
                        .ok_or_else(|| "UUID.leastSigBits descriptor is missing".to_owned())?;
                    let most = match data.fields.get(most_index) {
                        Some(FieldValue::Primitive(PrimitiveValue::Long(value))) => *value as u64,
                        _ => return Err("UUID.mostSigBits is not a long".into()),
                    };
                    let least = match data.fields.get(least_index) {
                        Some(FieldValue::Primitive(PrimitiveValue::Long(value))) => *value as u64,
                        _ => return Err("UUID.leastSigBits is not a long".into()),
                    };
                    let actual = Uuid::from_u128(((most as u128) << 64) | least as u128);
                    if uuid_map.contains_key(&actual) {
                        return Err(format!("sanitized graph retains original UUID {actual}"));
                    }
                }
            }
            ValueNode::Array { .. } | ValueNode::Class(_) => {}
        }
    }
    Ok(())
}

fn verify_sanitized_text(
    value: &str,
    identity_map: &HashMap<String, String>,
) -> Result<(), String> {
    if let Some(original) = identity_map.keys().find(|identity| value.contains(*identity)) {
        return Err(format!("sanitized graph retains player identity {original}"));
    }
    if value.contains("beta.xmage.today") || value.contains("beta.xmage.todayxq") {
        return Err("sanitized graph retains the beta server hostname".into());
    }
    for token in value.split(|character: char| !character.is_ascii_alphanumeric()) {
        let generated = ["ci", "peer"].iter().any(|prefix| {
            token
                .strip_prefix(prefix)
                .is_some_and(|digits| !digits.is_empty() && digits.bytes().all(|byte| byte.is_ascii_digit()))
        });
        if generated {
            return Err("sanitized graph retains a generated CI account identity".into());
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn discovers_generated_accounts_and_names_from_status_text() {
        let mut identities = Vec::new();
        collect_identity_candidates_from_text(
            "ci53245763875 has joined; peer45767434 has reconnected; Warflame has left XMage",
            &mut identities,
        );
        collect_identity_candidates_from_text(
            "Waiting for <font color='#20B2AA'>ci53245763875</font>",
            &mut identities,
        );
        identities.sort();
        identities.dedup();

        assert_eq!(
            identities,
            ["Warflame", "ci53245763875", "peer45767434"]
        );
    }

    #[test]
    fn replaces_player_names_only_at_text_boundaries() {
        let mut identities = HashMap::new();
        identities.insert("Warflame".to_owned(), "Player1".to_owned());
        identities.insert("ci53245763875".to_owned(), "Player2".to_owned());
        let sanitized = sanitize_text(
            "Warflame has left; waiting for ci53245763875; mage.view.PlayerView",
            &mut HashMap::new(),
            &identities,
        );
        assert_eq!(
            sanitized,
            "Player1 has left; waiting for Player2; mage.view.PlayerView"
        );
    }
}
