//! Decode JBoss callback pushes into lossless XMage callback envelopes.
//!
//! Original JBoss record bytes are retained before mapping. The callback payload
//! remains a Java object graph; compressed payloads are inflated under explicit
//! byte and compression-ratio limits.

use std::collections::{HashSet, VecDeque};
use std::io::{self, Read};

use bytes::Bytes;
use flate2::read::GzDecoder;
use uuid::Uuid;
use xmage_java_ser::{
    ArrayElements, ClassData, CustomData, DecodeError, DecodeLimits, FieldValue, JavaSerError,
    NodeId, ObjectGraph, PrimitiveValue, ValueNode, decode_stream,
};
use xmage_jboss_remoting::{
    BisocketError, CallbackSocket, InvocationBuilder, RemotingRecord, WireError,
};
use xmage_protocol::CallbackMethod;

use crate::callback::CallbackEnvelope;

const INVOCATION_REQUEST: &str = "org.jboss.remoting.InvocationRequest";
const REMOTE_INVOCATION: &str = "org.jboss.remoting.invocation.RemoteInvocation";
const CLIENT_CALLBACK: &str = "mage.interfaces.callback.ClientCallback";
const CLIENT_CALLBACK_METHOD: &str = "mage.interfaces.callback.ClientCallbackMethod";
const UUID_CLASS: &str = "java.util.UUID";
const ZIPPED_OBJECT: &str = "mage.remote.traffic.ZippedObjectImpl";
const BYTE_ARRAY: &str = "[B";

#[derive(Clone, Debug, Eq, PartialEq)]
pub enum CallbackDecodeError {
    MissingCallbackObject,
    WrongClass { expected: String, actual: String },
    MissingField { class: String, field: String },
    WrongFieldType { class: String, field: String },
    InvalidCallbackMethod,
    InvalidUuid,
    InvalidByteArray,
    SessionIdMismatch {
        expected: String,
        actual: Option<String>,
    },
    InvalidCompressedPayload(String),
    DecompressionBudget(DecodeError),
    Serialization(JavaSerError),
}

impl std::fmt::Display for CallbackDecodeError {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::MissingCallbackObject => {
                formatter.write_str("JBoss callback request does not contain a ClientCallback")
            }
            Self::WrongClass { expected, actual } => {
                write!(formatter, "expected Java object {expected}, got {actual}")
            }
            Self::MissingField { class, field } => {
                write!(formatter, "missing serialized field {class}.{field}")
            }
            Self::WrongFieldType { class, field } => {
                write!(formatter, "unexpected serialized type for {class}.{field}")
            }
            Self::InvalidCallbackMethod => {
                formatter.write_str("ClientCallback.method is not a ClientCallbackMethod enum")
            }
            Self::InvalidUuid => formatter.write_str("ClientCallback.objectId is not a valid UUID"),
            Self::InvalidByteArray => {
                formatter.write_str("ZippedObjectImpl.data is not a Java byte array")
            }
            Self::SessionIdMismatch { expected, actual } => write!(
                formatter,
                "callback InvocationRequest session ID mismatch: expected {expected:?}, got {actual:?}"
            ),
            Self::InvalidCompressedPayload(message) => {
                write!(formatter, "invalid GZIP callback payload: {message}")
            }
            Self::DecompressionBudget(error) => {
                write!(
                    formatter,
                    "callback decompression budget exceeded: {error:?}"
                )
            }
            Self::Serialization(error) => {
                write!(formatter, "callback Java serialization: {error:?}")
            }
        }
    }
}

impl std::error::Error for CallbackDecodeError {}

impl From<JavaSerError> for CallbackDecodeError {
    fn from(value: JavaSerError) -> Self {
        Self::Serialization(value)
    }
}

/// Decoded callback. The envelope owns the original JBoss record bytes;
/// payload_graph owns the callback data graph, which may be a separately
/// decoded GZIP/ObjectOutputStream stream.
#[derive(Debug)]
pub enum CallbackReceiveError {
    Socket(BisocketError),
    Decode(CallbackDecodeError),
    Wire(WireError),
    Closed,
}

impl std::fmt::Display for CallbackReceiveError {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Socket(error) => write!(formatter, "{error}"),
            Self::Decode(error) => write!(formatter, "{error}"),
            Self::Wire(error) => write!(formatter, "{error}"),
            Self::Closed => formatter.write_str("XMage closed the callback socket"),
        }
    }
}

impl std::error::Error for CallbackReceiveError {}

impl From<BisocketError> for CallbackReceiveError {
    fn from(value: BisocketError) -> Self {
        Self::Socket(value)
    }
}

impl From<CallbackDecodeError> for CallbackReceiveError {
    fn from(value: CallbackDecodeError) -> Self {
        Self::Decode(value)
    }
}

impl From<WireError> for CallbackReceiveError {
    fn from(value: WireError) -> Self {
        Self::Wire(value)
    }
}

#[derive(Clone, Debug)]
pub struct DecodedClientCallback {
    pub envelope: CallbackEnvelope,
    pub payload_graph: ObjectGraph,
    pub payload_node: Option<NodeId>,
    pub payload_was_compressed: bool,
    /// Decompressed Java-serialization stream bytes retained for compressed payloads.
    pub decompressed_payload_bytes: usize,
}

impl DecodedClientCallback {
    /// Wire bytes retained by the callback dispatcher: the raw outer record
    /// and any optional projection. Compressed payload bytes are decoded into
    /// payload_graph and the temporary inflated buffer is released immediately.
    pub fn retained_wire_bytes(&self) -> usize {
        self.envelope.retained_bytes()
    }
}

impl DecodedClientCallback {
    pub fn payload(&self) -> Option<&ValueNode> {
        self.payload_node
            .and_then(|node| self.payload_graph.node(node))
    }

    pub fn payload_method(&self) -> Option<CallbackMethod> {
        self.envelope.known_method()
    }
}

/// Decode one already-deserialized JBoss callback invocation.
///
/// raw_record_bytes are the exact bytes returned by
/// CallbackSocket::receive_record_with_raw, excluding only the ObjectStream
/// header negotiated when the socket was opened.
pub fn decode_callback_invocation(
    graph: ObjectGraph,
    invocation_root: NodeId,
    raw_record_bytes: impl Into<Bytes>,
    limits: DecodeLimits,
) -> Result<DecodedClientCallback, CallbackDecodeError> {
    let mut visited = HashSet::new();
    let callback_node = find_client_callback(
        &graph,
        invocation_root,
        0,
        limits.max_depth,
        &mut visited,
    )?
    .ok_or(CallbackDecodeError::MissingCallbackObject)?;

    let class_data = require_object_class(&graph, callback_node, CLIENT_CALLBACK)?;
    let message_id = match field_value(&graph, class_data, CLIENT_CALLBACK, "messageId")? {
        FieldValue::Primitive(PrimitiveValue::Int(value)) => *value,
        _ => {
            return Err(CallbackDecodeError::WrongFieldType {
                class: CLIENT_CALLBACK.into(),
                field: "messageId".into(),
            });
        }
    };

    let method_node = reference_field(&graph, class_data, CLIENT_CALLBACK, "method")?
        .ok_or(CallbackDecodeError::InvalidCallbackMethod)?;
    let method_name = match graph.node(method_node) {
        Some(ValueNode::Enum { class, constant }) => {
            let descriptor = graph
                .class(*class)
                .ok_or(CallbackDecodeError::InvalidCallbackMethod)?;
            if descriptor.name != CLIENT_CALLBACK_METHOD {
                return Err(CallbackDecodeError::InvalidCallbackMethod);
            }
            constant
                .try_to_string()
                .ok_or(CallbackDecodeError::InvalidCallbackMethod)?
        }
        _ => return Err(CallbackDecodeError::InvalidCallbackMethod),
    };

    let object_id = match reference_field(&graph, class_data, CLIENT_CALLBACK, "objectId")? {
        Some(node) => Some(decode_uuid(&graph, node)?),
        None => None,
    };

    let data_node = reference_field(&graph, class_data, CLIENT_CALLBACK, "data")?;
    let (payload_graph, payload_node, payload_was_compressed, decompressed_payload_bytes) =
        match data_node {
            None => (graph, None, false, 0),
            Some(node) if has_class(&graph, node, ZIPPED_OBJECT) => {
                let compressed = zipped_object_bytes(&graph, node)?;
                let decompressed = decompress_callback_payload(compressed, limits)?;
                let decompressed_len = decompressed.len();
                let mut inner_limits = limits;
                inner_limits.max_message_bytes = limits.max_decompressed_bytes;
                let decoded = decode_stream(&decompressed, inner_limits)?;
                let payload = decoded.graph.roots().first().copied();
                (decoded.graph, payload, true, decompressed_len)
            }
            Some(node) => (graph, Some(node), false, 0),
        };

    let envelope = CallbackEnvelope::new(
        method_name,
        message_id,
        object_id,
        raw_record_bytes.into(),
        None,
    );

    Ok(DecodedClientCallback {
        envelope,
        payload_graph,
        payload_node,
        payload_was_compressed,
        decompressed_payload_bytes,
    })
}

/// Mirrors the stock callback object traversal: follow InvocationRequest.arg,
/// or recurse through RemoteInvocation.params until ClientCallback is found.
/// Receive and decode one application callback from an already-open callback
/// socket. Transport ACKs are handled by CallbackSocket. Non-oneway callback
/// requests receive the InvocationResponse required by JBoss Remoting.
pub fn receive_callback(
    socket: &mut CallbackSocket,
    limits: DecodeLimits,
) -> Result<DecodedClientCallback, CallbackReceiveError> {
    receive_callback_inner(socket, limits, None)
}

/// Receive one callback and require its JBoss InvocationRequest to carry the
/// callback session ID registered on this transport.
pub fn receive_callback_for_session(
    socket: &mut CallbackSocket,
    limits: DecodeLimits,
    expected_session_id: &str,
) -> Result<DecodedClientCallback, CallbackReceiveError> {
    receive_callback_inner(socket, limits, Some(expected_session_id))
}

fn receive_callback_inner(
    socket: &mut CallbackSocket,
    limits: DecodeLimits,
    expected_session_id: Option<&str>,
) -> Result<DecodedClientCallback, CallbackReceiveError> {
    let (record, raw_record_bytes) = socket.receive_record_with_raw_bytes()?;
    decode_received_callback(socket, record, raw_record_bytes, limits, expected_session_id)
}

/// Try to receive and decode one callback without blocking. An incomplete
/// serialized record stays buffered in the socket for the next poll.
pub fn try_receive_callback(
    socket: &mut CallbackSocket,
    limits: DecodeLimits,
) -> Result<Option<DecodedClientCallback>, CallbackReceiveError> {
    try_receive_callback_inner(socket, limits, None)
}

/// Nonblocking, session-validated counterpart to try_receive_callback.
pub fn try_receive_callback_for_session(
    socket: &mut CallbackSocket,
    limits: DecodeLimits,
    expected_session_id: &str,
) -> Result<Option<DecodedClientCallback>, CallbackReceiveError> {
    try_receive_callback_inner(socket, limits, Some(expected_session_id))
}

fn try_receive_callback_inner(
    socket: &mut CallbackSocket,
    limits: DecodeLimits,
    expected_session_id: Option<&str>,
) -> Result<Option<DecodedClientCallback>, CallbackReceiveError> {
    let Some((record, raw_record_bytes)) = socket.try_receive_record_with_raw_bytes()? else {
        return Ok(None);
    };
    decode_received_callback(socket, record, raw_record_bytes, limits, expected_session_id).map(Some)
}

fn decode_received_callback(
    socket: &mut CallbackSocket,
    record: RemotingRecord,
    raw_record_bytes: Bytes,
    limits: DecodeLimits,
    expected_session_id: Option<&str>,
) -> Result<DecodedClientCallback, CallbackReceiveError> {
    let RemotingRecord::Message {
        payload, decoded, ..
    } = record
    else {
        return Err(CallbackReceiveError::Closed);
    };

    let (callback, session_id, oneway) = decode_callback_request(
        decoded.graph,
        payload,
        raw_record_bytes,
        limits,
        expected_session_id,
    )?;
    if !oneway {
        let response =
            InvocationBuilder::new().build_response(session_id.as_deref(), false, None, None)?;
        socket.send_message(&response.graph, &response.stream_items())?;
    }
    Ok(callback)
}

fn decode_callback_request(
    graph: ObjectGraph,
    invocation_root: NodeId,
    raw_record_bytes: Bytes,
    limits: DecodeLimits,
    expected_session_id: Option<&str>,
) -> Result<(DecodedClientCallback, Option<String>, bool), CallbackReceiveError> {
    let request_class_data = require_object_class(&graph, invocation_root, INVOCATION_REQUEST)?;
    let session_id = string_reference(
        &graph,
        reference_field(
            &graph,
            request_class_data,
            INVOCATION_REQUEST,
            "sessionId",
        )?,
    )?;
    validate_callback_session_id(session_id.as_deref(), expected_session_id)?;
    let oneway = request_payload_flag(&graph, request_class_data, "oneway")?
        .is_some_and(|value| value.eq_ignore_ascii_case("true") || value == "1");
    let callback =
        decode_callback_invocation(graph, invocation_root, raw_record_bytes, limits)?;
    Ok((callback, session_id, oneway))
}

fn validate_callback_session_id(
    actual: Option<&str>,
    expected: Option<&str>,
) -> Result<(), CallbackDecodeError> {
    if let Some(expected) = expected
        && actual != Some(expected)
    {
        return Err(CallbackDecodeError::SessionIdMismatch {
            expected: expected.to_owned(),
            actual: actual.map(str::to_owned),
        });
    }
    Ok(())
}

fn string_reference(
    graph: &ObjectGraph,
    node: Option<NodeId>,
) -> Result<Option<String>, CallbackDecodeError> {
    let Some(node) = node else {
        return Ok(None);
    };
    match graph.node(node) {
        Some(ValueNode::String(value)) => {
            value
                .try_to_string()
                .map(Some)
                .ok_or(CallbackDecodeError::WrongFieldType {
                    class: "java.lang.String".into(),
                    field: "value".into(),
                })
        }
        _ => Err(CallbackDecodeError::WrongFieldType {
            class: "java.lang.String".into(),
            field: "value".into(),
        }),
    }
}

fn request_payload_flag(
    graph: &ObjectGraph,
    request_class_data: &[ClassData],
    name: &str,
) -> Result<Option<String>, CallbackDecodeError> {
    let Some(payload) = reference_field(
        graph,
        request_class_data,
        INVOCATION_REQUEST,
        "requestPayload",
    )?
    else {
        return Ok(None);
    };
    let Some(ValueNode::Object { class_data }) = graph.node(payload) else {
        return Err(CallbackDecodeError::WrongFieldType {
            class: INVOCATION_REQUEST.into(),
            field: "requestPayload".into(),
        });
    };

    for data in class_data {
        if graph
            .class(data.class)
            .is_none_or(|descriptor| descriptor.name != "java.util.HashMap")
        {
            continue;
        }
        // HashMap custom data is a flat key/value sequence. Walk it in
        // pairs directly rather than allocating a temporary Vec per callback.
        let mut values = data.custom_data.iter().filter_map(|item| match item {
            CustomData::Value(node) => Some(Some(*node)),
            CustomData::Null => Some(None),
            CustomData::Block(_) => None,
        });

        while let Some(key) = values.next() {
            let Some(value) = values.next() else {
                break;
            };
            if string_reference(graph, key)?.as_deref() == Some(name) {
                return string_reference(graph, value);
            }
        }
        return Ok(None);
    }
    Ok(None)
}

fn find_client_callback(
    graph: &ObjectGraph,
    root: NodeId,
    root_depth: usize,
    max_depth: usize,
    visited: &mut HashSet<NodeId>,
) -> Result<Option<NodeId>, CallbackDecodeError> {
    // Breadth-first traversal ensures the first visit to a shared node is its
    // shallowest path. A global DFS visited set can otherwise suppress a valid
    // shorter path after first reaching the same object near the depth limit.
    let mut pending = VecDeque::from([(root, root_depth)]);
    while let Some((node, depth)) = pending.pop_front() {
        if depth > max_depth || !visited.insert(node) {
            continue;
        }
        let Some(ValueNode::Object { class_data }) = graph.node(node) else {
            continue;
        };

        if has_class_data(graph, class_data, CLIENT_CALLBACK) {
            return Ok(Some(node));
        }

        if has_class_data(graph, class_data, INVOCATION_REQUEST) {
            if let Some(argument) =
                reference_field(graph, class_data, INVOCATION_REQUEST, "arg")?
            {
                pending.push_back((argument, depth + 1));
            }
            continue;
        }

        if has_class_data(graph, class_data, REMOTE_INVOCATION) {
            let Some(parameters) =
                reference_field(graph, class_data, REMOTE_INVOCATION, "params")?
            else {
                continue;
            };
            let Some(ValueNode::Array {
                elements: ArrayElements::References(elements),
                ..
            }) = graph.node(parameters)
            else {
                return Err(CallbackDecodeError::WrongFieldType {
                    class: REMOTE_INVOCATION.into(),
                    field: "params".into(),
                });
            };

            pending.extend(
                elements
                    .iter()
                    .flatten()
                    .map(|child| (*child, depth + 1)),
            );
        }
    }
    Ok(None)
}

fn require_object_class<'a>(
    graph: &'a ObjectGraph,
    node: NodeId,
    expected: &str,
) -> Result<&'a [ClassData], CallbackDecodeError> {
    let Some(ValueNode::Object { class_data }) = graph.node(node) else {
        return Err(CallbackDecodeError::WrongClass {
            expected: expected.into(),
            actual: format!("{:?}", graph.node(node)),
        });
    };
    if !has_class_data(graph, class_data, expected) {
        let actual = class_data
            .last()
            .and_then(|data| graph.class(data.class))
            .map(|class| class.name.clone())
            .unwrap_or_else(|| "<unknown>".into());
        return Err(CallbackDecodeError::WrongClass {
            expected: expected.into(),
            actual,
        });
    }
    Ok(class_data)
}

fn has_class(graph: &ObjectGraph, node: NodeId, expected: &str) -> bool {
    match graph.node(node) {
        Some(ValueNode::Object { class_data }) => has_class_data(graph, class_data, expected),
        _ => false,
    }
}

fn has_class_data(graph: &ObjectGraph, class_data: &[ClassData], expected: &str) -> bool {
    class_data.iter().any(|data| {
        graph
            .class(data.class)
            .is_some_and(|descriptor| descriptor.name == expected)
    })
}

fn field_value<'a>(
    graph: &'a ObjectGraph,
    class_data: &'a [ClassData],
    class_name: &str,
    field_name: &str,
) -> Result<&'a FieldValue, CallbackDecodeError> {
    for data in class_data {
        let Some(descriptor) = graph.class(data.class) else {
            continue;
        };
        if descriptor.name != class_name {
            continue;
        }
        let index = descriptor
            .fields
            .iter()
            .position(|field| field.name == field_name)
            .ok_or_else(|| CallbackDecodeError::MissingField {
                class: class_name.into(),
                field: field_name.into(),
            })?;
        return data
            .fields
            .get(index)
            .ok_or_else(|| CallbackDecodeError::WrongFieldType {
                class: class_name.into(),
                field: field_name.into(),
            });
    }
    Err(CallbackDecodeError::MissingField {
        class: class_name.into(),
        field: field_name.into(),
    })
}

fn reference_field(
    graph: &ObjectGraph,
    class_data: &[ClassData],
    class_name: &str,
    field_name: &str,
) -> Result<Option<NodeId>, CallbackDecodeError> {
    match field_value(graph, class_data, class_name, field_name)? {
        FieldValue::Reference(value) => Ok(*value),
        FieldValue::Primitive(_) => Err(CallbackDecodeError::WrongFieldType {
            class: class_name.into(),
            field: field_name.into(),
        }),
    }
}

fn decode_uuid(graph: &ObjectGraph, node: NodeId) -> Result<Uuid, CallbackDecodeError> {
    let Some(ValueNode::Object { class_data }) = graph.node(node) else {
        return Err(CallbackDecodeError::InvalidUuid);
    };
    if !has_class_data(graph, class_data, UUID_CLASS) {
        return Err(CallbackDecodeError::InvalidUuid);
    }

    let read_long = |field_name: &str| -> Result<i64, CallbackDecodeError> {
        match field_value(graph, class_data, UUID_CLASS, field_name)? {
            FieldValue::Primitive(PrimitiveValue::Long(value)) => Ok(*value),
            _ => Err(CallbackDecodeError::WrongFieldType {
                class: UUID_CLASS.into(),
                field: field_name.into(),
            }),
        }
    };

    let most = read_long("mostSigBits")? as u64 as u128;
    let least = read_long("leastSigBits")? as u64 as u128;
    Ok(Uuid::from_u128((most << 64) | least))
}

fn zipped_object_bytes(
    graph: &ObjectGraph,
    node: NodeId,
) -> Result<&[PrimitiveValue], CallbackDecodeError> {
    let Some(ValueNode::Object { class_data }) = graph.node(node) else {
        return Err(CallbackDecodeError::InvalidByteArray);
    };
    let byte_array = reference_field(graph, class_data, ZIPPED_OBJECT, "data")?
        .ok_or(CallbackDecodeError::InvalidByteArray)?;
    let Some(ValueNode::Array {
        class,
        elements: ArrayElements::Primitive(values),
    }) = graph.node(byte_array)
    else {
        return Err(CallbackDecodeError::InvalidByteArray);
    };
    if graph
        .class(*class)
        .map(|descriptor| descriptor.name.as_str())
        != Some(BYTE_ARRAY)
        || values
            .iter()
            .any(|value| !matches!(value, PrimitiveValue::Byte(_)))
    {
        return Err(CallbackDecodeError::InvalidByteArray);
    }

    // Keep the compressed Java byte array in its original object graph. The
    // reader below adapts signed Java bytes to u8 on demand, avoiding a second
    // allocation/copy of the full compressed payload before GZIP inflation.
    Ok(values)
}

struct JavaByteArrayReader<'a> {
    values: &'a [PrimitiveValue],
    offset: usize,
}

impl Read for JavaByteArrayReader<'_> {
    fn read(&mut self, output: &mut [u8]) -> io::Result<usize> {
        let remaining = self.values.len().saturating_sub(self.offset);
        let count = output.len().min(remaining);
        for (slot, value) in output[..count]
            .iter_mut()
            .zip(&self.values[self.offset..self.offset + count])
        {
            let PrimitiveValue::Byte(byte) = value else {
                return Err(io::Error::other("invalid Java byte-array element"));
            };
            *slot = *byte as u8;
        }
        self.offset += count;
        Ok(count)
    }
}

fn decompress_callback_payload(
    compressed: &[PrimitiveValue],
    limits: DecodeLimits,
) -> Result<Vec<u8>, CallbackDecodeError> {
    let read_limit = limits.max_decompressed_bytes.checked_add(1).ok_or(
        CallbackDecodeError::DecompressionBudget(DecodeError::ArithmeticOverflow),
    )?;
    let decoder = GzDecoder::new(JavaByteArrayReader {
        values: compressed,
        offset: 0,
    });
    let mut decompressed = Vec::with_capacity(limits.max_decompressed_bytes.min(1024 * 1024));
    let mut bounded = decoder.take(read_limit as u64);
    bounded
        .read_to_end(&mut decompressed)
        .map_err(|error| CallbackDecodeError::InvalidCompressedPayload(error.to_string()))?;

    if decompressed.len() > limits.max_decompressed_bytes {
        return Err(CallbackDecodeError::DecompressionBudget(
            DecodeError::DecompressedTooLarge {
                limit: limits.max_decompressed_bytes,
                actual: decompressed.len(),
            },
        ));
    }

    xmage_java_ser::DecodeBudget::new(limits)
        .check_decompressed_bytes(compressed.len(), decompressed.len())
        .map_err(CallbackDecodeError::DecompressionBudget)?;

    Ok(decompressed)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn callback_session_id_validation_rejects_missing_and_mismatched_sessions() {
        assert!(validate_callback_session_id(
            Some("callback-session"),
            Some("callback-session")
        )
        .is_ok());

        assert_eq!(
            validate_callback_session_id(Some("stale-session"), Some("callback-session")),
            Err(CallbackDecodeError::SessionIdMismatch {
                expected: "callback-session".to_owned(),
                actual: Some("stale-session".to_owned()),
            })
        );
        assert_eq!(
            validate_callback_session_id(None, Some("callback-session")),
            Err(CallbackDecodeError::SessionIdMismatch {
                expected: "callback-session".to_owned(),
                actual: None,
            })
        );
    }

    #[test]
    fn callback_request_decoder_rejects_stale_and_missing_session_ids() {
        for (actual_session, expected_session) in [
            (Some("old-session"), "active-session+listener-session"),
            (Some("active-session"), "active-session+listener-session"),
            (
                Some("active-session+other-listener"),
                "active-session+listener-session",
            ),
            (None, "active-session+listener-session"),
        ] {
            let mut builder = GraphBuilder::new();
            let classes = classes(&mut builder);
            let payload = add_string(&mut builder, "callback payload");
            let root = add_callback(
                &mut builder,
                classes,
                Some(payload),
                91,
                actual_session,
                None,
            );
            let graph = builder.finish().unwrap();

            let error = decode_callback_request(
                graph,
                root,
                Bytes::from_static(b"raw-callback"),
                DecodeLimits::default(),
                Some(expected_session),
            )
            .unwrap_err();

            assert!(matches!(
                error,
                CallbackReceiveError::Decode(CallbackDecodeError::SessionIdMismatch {
                    expected,
                    actual,
                }) if expected == expected_session && actual.as_deref() == actual_session
            ));
        }
    }

    #[test]
    fn callback_request_decoder_accepts_jboss_listener_scoped_session_id() {
        let mut builder = GraphBuilder::new();
        let classes = classes(&mut builder);
        let payload = add_string(&mut builder, "callback payload");
        let root = add_callback(
            &mut builder,
            classes,
            Some(payload),
            92,
            Some("active-session+listener-session"),
            None,
        );
        let graph = builder.finish().unwrap();

        let (callback, session_id, _oneway) = decode_callback_request(
            graph,
            root,
            Bytes::from_static(b"raw-callback"),
            DecodeLimits::default(),
            Some("active-session+listener-session"),
        )
        .unwrap();

        assert_eq!(
            session_id.as_deref(),
            Some("active-session+listener-session")
        );
        assert_eq!(callback.envelope.message_id(), 92);
    }

    #[test]
    fn callback_graph_walk_does_not_revisit_shared_remote_invocations() {
        let mut builder = GraphBuilder::new();
        let remote_invocation = add_class(
            &mut builder,
            REMOTE_INVOCATION,
            vec![ClassField {
                name: "params".into(),
                type_code: b'[',
                signature: Some("[Ljava/lang/Object;".into()),
            }],
            0x02,
            None,
        );
        let object_array = add_class(&mut builder, "[Ljava.lang.Object;", vec![], 0x02, None);

        // A binary DAG with only 32 objects would require billions of visits
        // under a naive recursive walk that follows both shared references.
        const DEPTH: usize = 32;
        let objects: Vec<_> = (0..DEPTH)
            .map(|_| builder.reserve_node().unwrap())
            .collect();
        let arrays: Vec<_> = (0..DEPTH)
            .map(|_| builder.reserve_node().unwrap())
            .collect();

        for index in 0..DEPTH {
            let elements = if index == 0 {
                Vec::new()
            } else {
                vec![Some(objects[index - 1]), Some(objects[index - 1])]
            };
            builder
                .define_node(
                    arrays[index],
                    ValueNode::Array {
                        class: object_array,
                        elements: ArrayElements::References(elements),
                    },
                )
                .unwrap();
            builder
                .define_node(
                    objects[index],
                    ValueNode::Object {
                        class_data: vec![ClassData {
                            class: remote_invocation,
                            fields: vec![FieldValue::Reference(Some(arrays[index]))],
                            custom_data: vec![],
                        }],
                    },
                )
                .unwrap();
        }

        let graph = builder.finish().unwrap();
        let mut visited = HashSet::new();
        assert_eq!(
            find_client_callback(
                &graph,
                objects[DEPTH - 1],
                0,
                DecodeLimits::default().max_depth,
                &mut visited,
            )
            .unwrap(),
            None
        );
        assert_eq!(visited.len(), DEPTH);
    }

    #[test]
    fn callback_graph_walk_uses_the_shallowest_shared_path_for_depth_limits() {
        let mut builder = GraphBuilder::new();
        let remote_invocation = add_class(
            &mut builder,
            REMOTE_INVOCATION,
            vec![ClassField {
                name: "params".into(),
                type_code: b'[',
                signature: Some("[Ljava/lang/Object;".into()),
            }],
            0x02,
            None,
        );
        let callback = add_class(&mut builder, CLIENT_CALLBACK, vec![], 0x02, None);
        let object_array = add_class(&mut builder, "[Ljava.lang.Object;", vec![], 0x02, None);

        let root = builder.reserve_node().unwrap();
        let deep = builder.reserve_node().unwrap();
        let shared = builder.reserve_node().unwrap();
        let callback_node = builder.reserve_node().unwrap();
        let root_params = builder.reserve_node().unwrap();
        let deep_params = builder.reserve_node().unwrap();
        let shared_params = builder.reserve_node().unwrap();

        builder
            .define_node(
                root_params,
                ValueNode::Array {
                    class: object_array,
                    elements: ArrayElements::References(vec![Some(deep), Some(shared)]),
                },
            )
            .unwrap();
        builder
            .define_node(
                deep_params,
                ValueNode::Array {
                    class: object_array,
                    elements: ArrayElements::References(vec![Some(shared)]),
                },
            )
            .unwrap();
        builder
            .define_node(
                shared_params,
                ValueNode::Array {
                    class: object_array,
                    elements: ArrayElements::References(vec![Some(callback_node)]),
                },
            )
            .unwrap();

        for (node, params) in [(root, root_params), (deep, deep_params), (shared, shared_params)] {
            builder
                .define_node(
                    node,
                    ValueNode::Object {
                        class_data: vec![ClassData {
                            class: remote_invocation,
                            fields: vec![FieldValue::Reference(Some(params))],
                            custom_data: vec![],
                        }],
                    },
                )
                .unwrap();
        }
        builder
            .define_node(
                callback_node,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: callback,
                        fields: vec![],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let graph = builder.finish().unwrap();
        let mut visited = HashSet::new();
        assert_eq!(
            find_client_callback(&graph, root, 0, 2, &mut visited).unwrap(),
            Some(callback_node)
        );
    }

    #[test]
    fn java_byte_array_reader_preserves_unsigned_values_without_a_copy() {
        let values = [
            PrimitiveValue::Byte(-1),
            PrimitiveValue::Byte(0),
            PrimitiveValue::Byte(0x7f),
        ];
        let mut reader = JavaByteArrayReader {
            values: &values,
            offset: 0,
        };
        let mut output = [0u8; 4];
        assert_eq!(reader.read(&mut output).unwrap(), 3);
        assert_eq!(&output[..3], &[0xff, 0x00, 0x7f]);
        assert_eq!(reader.read(&mut output).unwrap(), 0);
    }

    use flate2::Compression;
    use flate2::write::GzEncoder;
    use std::io::{Read, Write};
    use std::net::{TcpListener, TcpStream};
    use std::thread;
    use std::time::Duration;
    use xmage_java_ser::{
        ClassDescriptor, ClassField, GraphBuilder, JavaString, StreamItem, encode_stream,
    };
    use xmage_jboss_remoting::{
        BisocketCommand, BisocketControl, RemotingConnection, decode_invocation_response,
    };

    #[derive(Clone, Copy)]
    struct TestClasses {
        invocation_request: xmage_java_ser::ClassId,
        callback: xmage_java_ser::ClassId,
        callback_method: xmage_java_ser::ClassId,
        uuid: xmage_java_ser::ClassId,
        client_callback: xmage_java_ser::ClassId,
        zipped_object: xmage_java_ser::ClassId,
        byte_array: xmage_java_ser::ClassId,
    }

    fn add_class(
        builder: &mut GraphBuilder,
        name: &str,
        fields: Vec<ClassField>,
        flags: u8,
        superclass: Option<xmage_java_ser::ClassId>,
    ) -> xmage_java_ser::ClassId {
        builder
            .add_class(ClassDescriptor {
                name: name.into(),
                serial_version_uid: 1,
                flags,
                fields,
                proxy_interfaces: vec![],
                annotations: vec![],
                superclass,
            })
            .unwrap()
    }

    fn classes(builder: &mut GraphBuilder) -> TestClasses {
        let invocation_request = add_class(
            builder,
            INVOCATION_REQUEST,
            vec![
                ClassField {
                    name: "arg".into(),
                    type_code: b'L',
                    signature: Some("Ljava/lang/Object;".into()),
                },
                ClassField {
                    name: "locator".into(),
                    type_code: b'L',
                    signature: Some("Lorg/jboss/remoting/InvokerLocator;".into()),
                },
                ClassField {
                    name: "requestPayload".into(),
                    type_code: b'L',
                    signature: Some("Ljava/util/Map;".into()),
                },
                ClassField {
                    name: "returnPayload".into(),
                    type_code: b'L',
                    signature: Some("Ljava/util/Map;".into()),
                },
                ClassField {
                    name: "sessionId".into(),
                    type_code: b'L',
                    signature: Some("Ljava/lang/String;".into()),
                },
                ClassField {
                    name: "subsystem".into(),
                    type_code: b'L',
                    signature: Some("Ljava/lang/String;".into()),
                },
            ],
            0x02,
            None,
        );
        let callback = add_class(
            builder,
            "org.jboss.remoting.callback.Callback",
            vec![],
            0x02,
            Some(invocation_request),
        );
        let callback_method = add_class(builder, CLIENT_CALLBACK_METHOD, vec![], 0x12, None);
        let uuid = add_class(
            builder,
            UUID_CLASS,
            vec![
                ClassField {
                    name: "leastSigBits".into(),
                    type_code: b'J',
                    signature: None,
                },
                ClassField {
                    name: "mostSigBits".into(),
                    type_code: b'J',
                    signature: None,
                },
            ],
            0x02,
            None,
        );
        let client_callback = add_class(
            builder,
            CLIENT_CALLBACK,
            vec![
                ClassField {
                    name: "messageId".into(),
                    type_code: b'I',
                    signature: None,
                },
                ClassField {
                    name: "data".into(),
                    type_code: b'L',
                    signature: Some("Ljava/lang/Object;".into()),
                },
                ClassField {
                    name: "method".into(),
                    type_code: b'L',
                    signature: Some("Lmage/interfaces/callback/ClientCallbackMethod;".into()),
                },
                ClassField {
                    name: "objectId".into(),
                    type_code: b'L',
                    signature: Some("Ljava/util/UUID;".into()),
                },
            ],
            0x02,
            None,
        );
        let zipped_object = add_class(
            builder,
            ZIPPED_OBJECT,
            vec![ClassField {
                name: "data".into(),
                type_code: b'[',
                signature: Some("[B".into()),
            }],
            0x02,
            None,
        );
        let byte_array = add_class(builder, BYTE_ARRAY, vec![], 0x02, None);

        TestClasses {
            invocation_request,
            callback,
            callback_method,
            uuid,
            client_callback,
            zipped_object,
            byte_array,
        }
    }

    fn add_string(builder: &mut GraphBuilder, value: &str) -> NodeId {
        let node = builder.reserve_node().unwrap();
        builder
            .define_node(node, ValueNode::String(JavaString::from(value)))
            .unwrap();
        node
    }

    fn add_callback(
        builder: &mut GraphBuilder,
        classes: TestClasses,
        data: Option<NodeId>,
        message_id: i32,
        session_id: Option<&str>,
        request_payload: Option<NodeId>,
    ) -> NodeId {
        add_callback_with_method(
            builder,
            classes,
            "GAME_SELECT",
            data,
            message_id,
            session_id,
            request_payload,
        )
    }

    fn add_callback_with_method(
        builder: &mut GraphBuilder,
        classes: TestClasses,
        method_name: &str,
        data: Option<NodeId>,
        message_id: i32,
        session_id: Option<&str>,
        request_payload: Option<NodeId>,
    ) -> NodeId {
        let method = builder.reserve_node().unwrap();
        builder
            .define_node(
                method,
                ValueNode::Enum {
                    class: classes.callback_method,
                    constant: JavaString::from(method_name),
                },
            )
            .unwrap();

        let uuid = builder.reserve_node().unwrap();
        builder
            .define_node(
                uuid,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: classes.uuid,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Long(2)),
                            FieldValue::Primitive(PrimitiveValue::Long(1)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let session = session_id.map(|value| add_string(builder, value));
        let callback_payload = builder.reserve_node().unwrap();
        builder
            .define_node(
                callback_payload,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: classes.client_callback,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Int(message_id)),
                            FieldValue::Reference(data),
                            FieldValue::Reference(Some(method)),
                            FieldValue::Reference(Some(uuid)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let root = builder.reserve_node().unwrap();
        builder
            .define_node(
                root,
                ValueNode::Object {
                    class_data: vec![
                        ClassData {
                            class: classes.invocation_request,
                            fields: vec![
                                FieldValue::Reference(Some(callback_payload)),
                                FieldValue::Reference(None),
                                FieldValue::Reference(request_payload),
                                FieldValue::Reference(None),
                                FieldValue::Reference(session),
                                FieldValue::Reference(None),
                            ],
                            custom_data: vec![],
                        },
                        ClassData {
                            class: classes.callback,
                            fields: vec![],
                            custom_data: vec![],
                        },
                    ],
                },
            )
            .unwrap();
        builder.add_root(root).unwrap();
        root
    }

    #[test]
    fn replay_game_callback_carries_its_game_uuid_as_object_id_without_data() {
        let mut builder = GraphBuilder::new();
        let classes = classes(&mut builder);
        let root = add_callback_with_method(
            &mut builder,
            classes,
            "REPLAY_GAME",
            None,
            74,
            None,
            None,
        );
        let graph = builder.finish().unwrap();
        let decoded = decode_callback_invocation(
            graph,
            root,
            Bytes::from_static(b"replay-callback"),
            DecodeLimits::default(),
        )
        .unwrap();

        assert_eq!(decoded.envelope.method_name(), "REPLAY_GAME");
        assert_eq!(decoded.envelope.message_id(), 74);
        assert_eq!(
            decoded.envelope.object_id(),
            Some(Uuid::from_u128((1u128 << 64) | 2))
        );
        assert!(decoded.payload_node.is_none());
        assert!(decoded.payload().is_none());
    }

    #[test]
    fn decodes_uncompressed_callback_and_preserves_original_record_bytes() {
        let mut builder = GraphBuilder::new();
        let classes = classes(&mut builder);
        let text = add_string(&mut builder, "selection prompt");
        let root = add_callback(&mut builder, classes, Some(text), 73, None, None);
        let graph = builder.finish().unwrap();
        let raw = vec![0x77, 0x01, 0x16, 0x79, 0x73];

        let decoded =
            decode_callback_invocation(graph, root, raw.clone(), DecodeLimits::default()).unwrap();

        assert_eq!(decoded.envelope.method_name(), "GAME_SELECT");
        assert_eq!(decoded.envelope.message_id(), 73);
        assert_eq!(
            decoded.envelope.object_id(),
            Some(Uuid::from_u128((1u128 << 64) | 2))
        );
        assert_eq!(decoded.envelope.raw_serialized_callback().as_ref(), raw);
        assert!(!decoded.payload_was_compressed);
        assert!(matches!(
            decoded.payload(),
            Some(ValueNode::String(value))
                if value.try_to_string().as_deref() == Some("selection prompt")
        ));
    }

    #[test]
    fn inflates_zipped_object_and_decodes_its_java_stream() {
        let mut inner_builder = GraphBuilder::new();
        let inner_root = add_string(&mut inner_builder, "compressed prompt");
        inner_builder.add_root(inner_root).unwrap();
        let inner_graph = inner_builder.finish().unwrap();
        let inner_stream = encode_stream(
            &inner_graph,
            &[StreamItem::Object(inner_root)],
            DecodeLimits::default(),
        )
        .unwrap();

        let mut encoder = GzEncoder::new(Vec::new(), Compression::default());
        encoder.write_all(&inner_stream).unwrap();
        let compressed = encoder.finish().unwrap();

        let mut outer = GraphBuilder::new();
        let classes = classes(&mut outer);
        let byte_array = outer.reserve_node().unwrap();
        outer
            .define_node(
                byte_array,
                ValueNode::Array {
                    class: classes.byte_array,
                    elements: ArrayElements::Primitive(
                        compressed
                            .iter()
                            .map(|byte| PrimitiveValue::Byte(*byte as i8))
                            .collect(),
                    ),
                },
            )
            .unwrap();
        let zipped = outer.reserve_node().unwrap();
        outer
            .define_node(
                zipped,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: classes.zipped_object,
                        fields: vec![FieldValue::Reference(Some(byte_array))],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();
        let root = add_callback(&mut outer, classes, Some(zipped), 74, None, None);
        let graph = outer.finish().unwrap();

        let decoded = decode_callback_invocation(
            graph,
            root,
            b"raw-jboss-record".to_vec(),
            DecodeLimits::default(),
        )
        .unwrap();

        assert!(decoded.payload_was_compressed);
        assert_eq!(decoded.envelope.message_id(), 74);
        assert!(matches!(
            decoded.payload(),
            Some(ValueNode::String(value))
                if value.try_to_string().as_deref() == Some("compressed prompt")
        ));
    }

    #[test]
    fn reads_oneway_flag_from_invocation_request_payload_map() {
        let mut builder = GraphBuilder::new();
        let hash_map = builder
            .add_class(ClassDescriptor {
                name: "java.util.HashMap".into(),
                serial_version_uid: 1,
                flags: 0x03,
                fields: vec![
                    ClassField {
                        name: "loadFactor".into(),
                        type_code: b'F',
                        signature: None,
                    },
                    ClassField {
                        name: "threshold".into(),
                        type_code: b'I',
                        signature: None,
                    },
                ],
                proxy_interfaces: vec![],
                annotations: vec![],
                superclass: None,
            })
            .unwrap();
        let key = add_string(&mut builder, "oneway");
        let value = add_string(&mut builder, "true");
        let map = builder.reserve_node().unwrap();
        builder
            .define_node(
                map,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: hash_map,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Float(0.75)),
                            FieldValue::Primitive(PrimitiveValue::Int(12)),
                        ],
                        custom_data: vec![
                            CustomData::Block(vec![0, 0, 0, 16, 0, 0, 0, 1]),
                            CustomData::Value(key),
                            CustomData::Value(value),
                        ],
                    }],
                },
            )
            .unwrap();

        let request_class = builder
            .add_class(ClassDescriptor {
                name: INVOCATION_REQUEST.into(),
                serial_version_uid: 1,
                flags: 0x02,
                fields: vec![
                    ClassField {
                        name: "arg".into(),
                        type_code: b'L',
                        signature: Some("Ljava/lang/Object;".into()),
                    },
                    ClassField {
                        name: "locator".into(),
                        type_code: b'L',
                        signature: Some("Lorg/jboss/remoting/InvokerLocator;".into()),
                    },
                    ClassField {
                        name: "requestPayload".into(),
                        type_code: b'L',
                        signature: Some("Ljava/util/Map;".into()),
                    },
                    ClassField {
                        name: "returnPayload".into(),
                        type_code: b'L',
                        signature: Some("Ljava/util/Map;".into()),
                    },
                    ClassField {
                        name: "sessionId".into(),
                        type_code: b'L',
                        signature: Some("Ljava/lang/String;".into()),
                    },
                    ClassField {
                        name: "subsystem".into(),
                        type_code: b'L',
                        signature: Some("Ljava/lang/String;".into()),
                    },
                ],
                proxy_interfaces: vec![],
                annotations: vec![],
                superclass: None,
            })
            .unwrap();
        let root = builder.reserve_node().unwrap();
        builder
            .define_node(
                root,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: request_class,
                        fields: vec![
                            FieldValue::Reference(None),
                            FieldValue::Reference(None),
                            FieldValue::Reference(Some(map)),
                            FieldValue::Reference(None),
                            FieldValue::Reference(None),
                            FieldValue::Reference(None),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();
        builder.add_root(root).unwrap();
        let graph = builder.finish().unwrap();
        let request_data = require_object_class(&graph, root, INVOCATION_REQUEST).unwrap();

        assert_eq!(
            request_payload_flag(&graph, request_data, "oneway")
                .unwrap()
                .as_deref(),
            Some("true")
        );
        assert_eq!(
            request_payload_flag(&graph, request_data, "missing").unwrap(),
            None
        );
    }

    fn add_request_payload_flag(builder: &mut GraphBuilder, name: &str, value: &str) -> NodeId {
        let hash_map = add_class(
            builder,
            "java.util.HashMap",
            vec![
                ClassField {
                    name: "loadFactor".into(),
                    type_code: b'F',
                    signature: None,
                },
                ClassField {
                    name: "threshold".into(),
                    type_code: b'I',
                    signature: None,
                },
            ],
            0x03,
            None,
        );
        let key = add_string(builder, name);
        let value = add_string(builder, value);
        let map = builder.reserve_node().unwrap();
        builder
            .define_node(
                map,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: hash_map,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Float(0.75)),
                            FieldValue::Primitive(PrimitiveValue::Int(12)),
                        ],
                        custom_data: vec![
                            CustomData::Block(vec![0, 0, 0, 16, 0, 0, 0, 1]),
                            CustomData::Value(key),
                            CustomData::Value(value),
                        ],
                    }],
                },
            )
            .unwrap();
        map
    }

    fn read_bisocket_action(stream: &mut TcpStream) -> u8 {
        let mut header = [0u8; 3];
        stream.read_exact(&mut header).unwrap();
        let length = u16::from_be_bytes([header[1], header[2]]) as usize;
        let mut listener_id = vec![0u8; length];
        stream.read_exact(&mut listener_id).unwrap();
        header[0]
    }

    #[test]
    fn receive_callback_sends_invocation_response_for_non_oneway_request() {
        let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let address = listener.local_addr().unwrap();
        let limits = DecodeLimits::default();

        let server = thread::spawn(move || {
            let (mut control_stream, _) = listener.accept().unwrap();
            assert_eq!(read_bisocket_action(&mut control_stream), 2);
            control_stream.write_all(&[4]).unwrap();

            let (mut callback_stream, _) = listener.accept().unwrap();
            assert_eq!(read_bisocket_action(&mut callback_stream), 4);
            let mut callback =
                RemotingConnection::handshake(callback_stream, Duration::from_secs(2), limits)
                    .unwrap();

            let mut builder = GraphBuilder::new();
            let classes = classes(&mut builder);
            let payload = add_string(&mut builder, "callback prompt");
            let request_payload = add_request_payload_flag(&mut builder, "oneway", "false");
            let root = add_callback(
                &mut builder,
                classes,
                Some(payload),
                91,
                Some("callback-session"),
                Some(request_payload),
            );
            let graph = builder.finish().unwrap();
            callback
                .send_message(
                    &graph,
                    &[
                        StreamItem::BlockData(vec![22]),
                        StreamItem::Reset,
                        StreamItem::Object(root),
                    ],
                )
                .unwrap();

            let response = callback.receive_record().unwrap();
            let xmage_jboss_remoting::RemotingRecord::Message {
                payload, decoded, ..
            } = response
            else {
                panic!("expected callback InvocationResponse");
            };
            let response = decode_invocation_response(&decoded.graph, payload).unwrap();
            assert_eq!(response.session_id.as_deref(), Some("callback-session"));
            assert!(!response.is_exception);
            assert!(response.result.is_none());
            assert!(response.payload.is_none());
        });

        let mut control = BisocketControl::connect(
            address,
            "listener-ack-test",
            Duration::from_secs(2),
            Duration::from_secs(2),
            limits,
        )
        .unwrap();
        assert_eq!(
            control.receive_command().unwrap(),
            BisocketCommand::CreateCallbackSocket
        );
        let mut socket = control.open_callback_socket().unwrap();
        let mut dispatcher = crate::callback_dispatch::CallbackDispatcher::new(
            91,
            crate::callback_dispatch::CallbackDispatchLimits::default(),
        );
        let queued = dispatcher.receive_one(&mut socket, limits).unwrap();
        assert_eq!(queued.ready_callbacks, 1);
        let callback = dispatcher.pop_ready().unwrap();

        assert_eq!(callback.envelope.method_name(), "GAME_SELECT");
        assert_eq!(callback.envelope.message_id(), 91);
        assert!(!callback.payload_was_compressed);
        assert!(matches!(
            callback.payload(),
            Some(ValueNode::String(value))
                if value.try_to_string().as_deref() == Some("callback prompt")
        ));

        server.join().unwrap();
    }

    #[test]
    fn receive_callback_does_not_reply_to_oneway_request() {
        let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let address = listener.local_addr().unwrap();
        let limits = DecodeLimits::default();

        let server = thread::spawn(move || {
            let (mut control_stream, _) = listener.accept().unwrap();
            assert_eq!(read_bisocket_action(&mut control_stream), 2);
            control_stream.write_all(&[4]).unwrap();

            let (mut callback_stream, _) = listener.accept().unwrap();
            assert_eq!(read_bisocket_action(&mut callback_stream), 4);
            let mut callback =
                RemotingConnection::handshake(callback_stream, Duration::from_secs(2), limits)
                    .unwrap();

            let mut builder = GraphBuilder::new();
            let classes = classes(&mut builder);
            let payload = add_string(&mut builder, "oneway callback payload");
            let request_payload = add_request_payload_flag(&mut builder, "oneway", "true");
            let root = add_callback(
                &mut builder,
                classes,
                Some(payload),
                92,
                Some("callback-session"),
                Some(request_payload),
            );
            let graph = builder.finish().unwrap();

            callback
                .send_message(
                    &graph,
                    &[
                        StreamItem::BlockData(vec![22]),
                        StreamItem::Reset,
                        StreamItem::Object(root),
                    ],
                )
                .unwrap();

            callback
                .set_read_timeout(Some(Duration::from_millis(200)))
                .unwrap();
            assert!(
                callback.receive_record().is_err(),
                "oneway callback must not receive an InvocationResponse"
            );
        });

        let mut control = BisocketControl::connect(
            address,
            "listener-oneway-test",
            Duration::from_secs(2),
            Duration::from_secs(2),
            limits,
        )
        .unwrap();
        assert_eq!(
            control.receive_command().unwrap(),
            BisocketCommand::CreateCallbackSocket
        );
        let mut socket = control.open_callback_socket().unwrap();
        let callback = receive_callback(&mut socket, limits).unwrap();

        assert_eq!(callback.envelope.method_name(), "GAME_SELECT");
        assert_eq!(callback.envelope.message_id(), 92);
        assert!(matches!(
            callback.payload(),
            Some(ValueNode::String(value))
                if value.try_to_string().as_deref() == Some("oneway callback payload")
        ));

        server.join().unwrap();
    }

    #[test]
    fn rejects_gzip_payloads_over_decompression_budget() {
        let mut inner_builder = GraphBuilder::new();
        let inner_root = add_string(&mut inner_builder, &"x".repeat(2048));
        inner_builder.add_root(inner_root).unwrap();
        let inner_graph = inner_builder.finish().unwrap();
        let stream = encode_stream(
            &inner_graph,
            &[StreamItem::Object(inner_root)],
            DecodeLimits::default(),
        )
        .unwrap();
        let mut encoder = GzEncoder::new(Vec::new(), Compression::default());
        encoder.write_all(&stream).unwrap();
        let compressed = encoder.finish().unwrap();

        let mut builder = GraphBuilder::new();
        let classes = classes(&mut builder);
        let byte_array = builder.reserve_node().unwrap();
        builder
            .define_node(
                byte_array,
                ValueNode::Array {
                    class: classes.byte_array,
                    elements: ArrayElements::Primitive(
                        compressed
                            .iter()
                            .map(|byte| PrimitiveValue::Byte(*byte as i8))
                            .collect(),
                    ),
                },
            )
            .unwrap();
        let zipped = builder.reserve_node().unwrap();
        builder
            .define_node(
                zipped,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: classes.zipped_object,
                        fields: vec![FieldValue::Reference(Some(byte_array))],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();
        let root = add_callback(&mut builder, classes, Some(zipped), 75, None, None);
        let graph = builder.finish().unwrap();

        let limits = DecodeLimits {
            max_decompressed_bytes: 128,
            ..DecodeLimits::default()
        };
        assert!(matches!(
            decode_callback_invocation(graph, root, vec![], limits),
            Err(CallbackDecodeError::DecompressionBudget(
                DecodeError::DecompressedTooLarge { .. }
            ))
        ));
    }
}
