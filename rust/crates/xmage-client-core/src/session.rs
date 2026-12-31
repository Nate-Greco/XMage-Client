//! A serialized request/response channel for an established MageServer session.
//!
//! This module owns the primary RPC socket, user-login sequence, and callback
//! listener registration. CallbackTransport owns the separate Bisocket control
//! and callback sockets; application code owns timer execution, connection
//! pooling, and recovery of a broken action-2 control connection.

use std::fmt;
use std::net::SocketAddr;
use std::time::Duration;

use xmage_java_ser::{
    ArrayElements, CustomData, DecodeLimits, FieldValue, NodeId, ObjectGraph, PrimitiveValue,
    ValueNode,
};
use xmage_jboss_remoting::{
    BisocketError, CALLBACK_SUBSYSTEM, ConnectionError, InvocationBuilder, InvocationResponseView,
    InvokerLocatorView, MageUserData, RemotingConnection, RemotingMessage, RemotingRecord,
    RpcArgument, WireError, decode_invocation_response, decode_invoker_locator,
};

use crate::callback_transport::{
    CallbackTransport, CallbackTransportConfig, CallbackTransportError,
};

const DEFAULT_REQUEST_METADATA: &[(&str, &str)] = &[
    ("writeTimeout", "10000"),
    ("generalizeSocketException", "true"),
];

#[derive(Debug)]
pub enum RpcError {
    Connection(ConnectionError),
    Bisocket(BisocketError),
    Wire(WireError),
    ServerClosed,
    InvalidServerState,
    AuthenticationRejected,
    InvalidBooleanResult {
        operation: &'static str,
    },
    ServerException {
        operation: &'static str,
        response: Box<RpcResponse>,
    },
    CallbackRegistrationIncomplete {
        operation: &'static str,
        failure: Box<RpcError>,
    },
    CallbackRegistrationCleanupFailed {
        operation: &'static str,
        failure: Box<RpcError>,
        cleanup: Box<RpcError>,
    },
    VersionMismatch {
        expected: Box<ClientMageVersion>,
        actual: Box<ClientMageVersion>,
    },
    SessionIdMismatch {
        expected: String,
        actual: Option<String>,
    },
}

impl RpcError {
    /// Whether another request can safely use the primary request/response stream.
    pub(crate) fn has_ambiguous_primary_exchange(&self) -> bool {
        match self {
            Self::Connection(_) | Self::ServerClosed => true,
            Self::CallbackRegistrationIncomplete { failure, .. } => {
                failure.has_ambiguous_primary_exchange()
            }
            Self::CallbackRegistrationCleanupFailed { failure, cleanup, .. } => {
                failure.has_ambiguous_primary_exchange()
                    || cleanup.has_ambiguous_primary_exchange()
            }
            _ => false,
        }
    }
}

impl fmt::Display for RpcError {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Connection(error) => write!(formatter, "{error}"),
            Self::Bisocket(error) => write!(formatter, "{error}"),
            Self::Wire(error) => write!(formatter, "{error}"),
            Self::ServerClosed => formatter.write_str("XMage closed the RPC connection"),
            Self::InvalidServerState => {
                formatter.write_str("XMage returned a missing or invalid ServerState")
            }
            Self::AuthenticationRejected => {
                formatter.write_str("XMage rejected the login credentials or session")
            }
            Self::InvalidBooleanResult { operation } => {
                write!(formatter, "XMage {operation} returned a non-Boolean result")
            }
            Self::ServerException {
                operation,
                response,
            } => {
                write!(formatter, "XMage {operation} returned a server exception")?;
                if let Some(summary) = response.exception_summary() {
                    write!(formatter, ": {summary}")?;
                }
                Ok(())
            }
            Self::CallbackRegistrationIncomplete { operation, failure } => write!(
                formatter,
                "XMage {operation} failed after addListener succeeded; the server may still have the callback listener registered: {failure}"
            ),
            Self::CallbackRegistrationCleanupFailed {
                operation,
                failure,
                cleanup,
            } => write!(
                formatter,
                "XMage {operation} failed: {failure}; removing the partially registered callback listener also failed: {cleanup}"
            ),
            Self::VersionMismatch { expected, actual } => write!(
                formatter,
                "XMage version mismatch: client {}.{}.{}-{}, server {}.{}.{}-{}",
                expected.major,
                expected.minor,
                expected.release,
                expected.release_info,
                actual.major,
                actual.minor,
                actual.release,
                actual.release_info
            ),
            Self::SessionIdMismatch { expected, actual } => match actual {
                Some(actual) => write!(
                    formatter,
                    "XMage response belongs to session {actual}, expected {expected}"
                ),
                None => write!(
                    formatter,
                    "XMage response omitted its session ID; expected {expected}"
                ),
            },
        }
    }
}

impl std::error::Error for RpcError {}

/// How an RPC response's JBoss session ID should be validated.
#[derive(Clone, Copy)]
enum ExpectedSessionId<'a> {
    None,
    Current,
    Explicit(&'a str),
}

impl From<ConnectionError> for RpcError {
    fn from(value: ConnectionError) -> Self {
        Self::Connection(value)
    }
}

impl From<BisocketError> for RpcError {
    fn from(value: BisocketError) -> Self {
        Self::Bisocket(value)
    }
}

impl From<WireError> for RpcError {
    fn from(value: WireError) -> Self {
        Self::Wire(value)
    }
}

/// Decoded response together with the lossless object graph that owns its
/// result and payload NodeIds. Unknown result DTOs remain inspectable.
#[derive(Clone, Debug)]
pub struct RpcResponse {
    pub graph: ObjectGraph,
    pub envelope: InvocationResponseView,
}

/// Successful user login and the server metadata received during bootstrap.
///
/// The server-state response is retained because its complex collection fields
/// are NodeIds into that response's object graph.
#[derive(Clone, Debug)]
pub struct UserLoginResult {
    pub connect_user_response: RpcResponse,
    pub server_state_response: RpcResponse,
    pub server_state: ServerStateView,
    pub user_data_response: RpcResponse,
    /// XMage's stock client does not gate login on this Boolean, but exposing
    /// it lets callers inspect the result of applying the preferences.
    pub user_data_accepted: Option<bool>,
}

/// Responses from addListener and the follow-up empty CALLBACK stream request.
pub struct CallbackTransportRegistration {
    pub add_listener_response: RpcResponse,
    pub stream_open_response: RpcResponse,
}

/// Connection parameters used to create a fresh primary JBoss RPC socket.
#[derive(Clone, Copy, Debug)]
pub struct MageServerConnectionConfig {
    pub address: SocketAddr,
    pub connect_timeout: Duration,
    pub io_timeout: Duration,
    pub decode_limits: DecodeLimits,
}

impl MageServerConnectionConfig {
    pub fn new(address: SocketAddr) -> Self {
        Self {
            address,
            connect_timeout: Duration::from_secs(10),
            io_timeout: Duration::from_secs(30),
            decode_limits: DecodeLimits::default(),
        }
    }

    pub fn with_timeouts(mut self, connect_timeout: Duration, io_timeout: Duration) -> Self {
        self.connect_timeout = connect_timeout;
        self.io_timeout = io_timeout;
        self
    }

    pub fn with_decode_limits(mut self, decode_limits: DecodeLimits) -> Self {
        self.decode_limits = decode_limits;
        self
    }
}

/// Callback transport and login state after stock-order XMage startup.
pub struct ConnectedUserSession {
    pub callback_transport: CallbackTransport,
    pub callback_registration: CallbackTransportRegistration,
    pub login: UserLoginResult,
}

/// Stage at which combined callback setup and user login failed.
#[derive(Debug)]
pub enum UserSessionStartFailure {
    PrimaryConnection(Box<RpcError>),
    CallbackSessionIdMismatch,
    CallbackRegistration(Box<RpcError>),
    CallbackSocket(Box<CallbackTransportError>),
    Login(Box<RpcError>),
}

/// Startup failure with optional server-side listener cleanup failure.
#[derive(Debug)]
pub struct UserSessionStartError {
    pub failure: UserSessionStartFailure,
    pub cleanup_error: Option<Box<RpcError>>,
}

impl UserSessionStartError {
    /// Whether callers may issue further cleanup RPCs on the primary connection.
    pub fn can_continue_primary_rpc(&self) -> bool {
        match &self.failure {
            UserSessionStartFailure::PrimaryConnection(_) => false,
            UserSessionStartFailure::CallbackSessionIdMismatch
            | UserSessionStartFailure::CallbackSocket(_) => true,
            UserSessionStartFailure::CallbackRegistration(error) => {
                !error.has_ambiguous_primary_exchange()
            }
            UserSessionStartFailure::Login(error) => {
                !error.has_ambiguous_primary_exchange()
                    && self
                        .cleanup_error
                        .as_deref()
                        .is_none_or(|cleanup| !cleanup.has_ambiguous_primary_exchange())
            }
        }
    }
}

impl fmt::Display for UserSessionStartError {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match &self.failure {
            UserSessionStartFailure::PrimaryConnection(error) => {
                write!(formatter, "primary RPC reconnect failed: {error}")
            }
            UserSessionStartFailure::CallbackSessionIdMismatch => formatter
                .write_str("callback transport session ID must match the XMage player session ID"),
            UserSessionStartFailure::CallbackRegistration(error) => {
                write!(formatter, "callback listener registration failed: {error}")
            }
            UserSessionStartFailure::CallbackSocket(error) => {
                write!(formatter, "callback socket startup failed: {error}")
            }
            UserSessionStartFailure::Login(error) => {
                write!(formatter, "XMage user login failed: {error}")
            }
        }?;
        if let Some(cleanup) = &self.cleanup_error {
            write!(
                formatter,
                "; callback listener cleanup also failed: {cleanup}"
            )?;
        }
        if !self.can_continue_primary_rpc() {
            formatter.write_str(
                "; further cleanup RPCs were skipped because the primary response stream may be desynchronized"
            )?;
        }
        Ok(())
    }
}

impl std::error::Error for UserSessionStartError {}

/// Borrowed inputs for the stock XMage user-login sequence.
#[derive(Clone, Debug)]
pub struct UserLoginRequest<'a> {
    pub username: &'a str,
    pub password: &'a str,
    pub player_session_id: &'a str,
    pub restore_session_id: Option<&'a str>,
    pub version: &'a ClientMageVersion,
    pub user_id_str: Option<&'a str>,
    pub user_data: &'a MageUserData,
}

fn truncate_utf8(value: &mut String, max_bytes: usize) {
    if value.len() <= max_bytes {
        return;
    }
    let mut boundary = max_bytes;
    while !value.is_char_boundary(boundary) {
        boundary -= 1;
    }
    value.truncate(boundary);
}

impl RpcResponse {
    pub fn is_exception(&self) -> bool {
        self.envelope.is_exception
    }

    /// Best-effort, bounded summary of a remote Java exception. This keeps
    /// useful server diagnostics while avoiding a dump of the entire object
    /// graph or arbitrary serialized callback/user data.
    pub fn exception_summary(&self) -> Option<String> {
        fn visit(
            graph: &ObjectGraph,
            node: NodeId,
            visited: &mut std::collections::HashSet<NodeId>,
            depth: usize,
        ) -> Option<String> {
            if depth >= 5 || !visited.insert(node) {
                return None;
            }
            let ValueNode::Object { class_data } = graph.node(node)? else {
                return match graph.node(node)? {
                    ValueNode::String(value) => value.try_to_string(),
                    _ => None,
                };
            };

            let mut exception_class = None;
            let mut message = None;
            let mut nested = Vec::new();
            for data in class_data {
                let Some(descriptor) = graph.class(data.class) else {
                    continue;
                };
                exception_class = Some(descriptor.name.clone());
                for (field, value) in descriptor.fields.iter().zip(&data.fields) {
                    let FieldValue::Reference(Some(reference)) = value else {
                        continue;
                    };
                    match field.name.as_str() {
                        "detailMessage" | "message" => {
                            if let Some(ValueNode::String(value)) = graph.node(*reference) {
                                message = value.try_to_string();
                            }
                        }
                        // InvocationTargetException uses target; Throwable uses cause.
                        "target" | "cause" => nested.push(*reference),
                        _ => {}
                    }
                }
            }

            if let Some(message) = message.as_mut() {
                truncate_utf8(message, 512);
            }
            let head = match (exception_class, message) {
                (Some(class), Some(message)) => format!("{class}: {message}"),
                (Some(class), None) => class,
                (None, Some(message)) => message,
                (None, None) => String::new(),
            };
            let cause = nested
                .into_iter()
                .find_map(|reference| visit(graph, reference, visited, depth + 1));
            match (head.is_empty(), cause) {
                (false, Some(cause)) => Some(format!("{head} -> {cause}")),
                (false, None) => Some(head),
                (true, Some(cause)) => Some(cause),
                (true, None) => None,
            }
        }

        let root = self.result().or(self.payload())?;
        visit(&self.graph, root, &mut std::collections::HashSet::new(), 0)
    }

    pub fn result(&self) -> Option<xmage_java_ser::NodeId> {
        self.envelope.result
    }

    pub fn payload(&self) -> Option<xmage_java_ser::NodeId> {
        self.envelope.payload
    }

    pub fn result_string(&self) -> Option<String> {
        let node = self.result()?;
        match self.graph.node(node)? {
            ValueNode::String(value) => value.try_to_string(),
            _ => None,
        }
    }

    /// Read a boxed java.lang.Boolean RPC result without projecting the full
    /// Java object graph to JSON. A missing/non-Boolean result stays None.
    pub fn result_boolean(&self) -> Option<bool> {
        let node = self.result()?;
        boxed_java_boolean(&self.graph, node)
    }

    /// Decode a java.util.UUID result from its two serialized 64-bit fields.
    pub fn result_uuid(&self) -> Option<u128> {
        let node = self.result()?;
        let ValueNode::Object { class_data } = self.graph.node(node)? else {
            return None;
        };
        let data = class_data.iter().find(|data| {
            self.graph
                .class(data.class)
                .is_some_and(|descriptor| descriptor.name == "java.util.UUID")
        })?;
        let descriptor = self.graph.class(data.class)?;
        let mut most_significant = None;
        let mut least_significant = None;
        for (field, value) in descriptor.fields.iter().zip(&data.fields) {
            let FieldValue::Primitive(PrimitiveValue::Long(value)) = value else {
                continue;
            };
            match field.name.as_str() {
                "mostSigBits" => most_significant = Some(*value as u64),
                "leastSigBits" => least_significant = Some(*value as u64),
                _ => {}
            }
        }
        Some(
            (u128::from(most_significant?) << 64)
                | u128::from(least_significant?),
        )
    }

    /// Decode the scalar ServerState view while retaining this response's
    /// complete graph for richer metadata such as GameTypeView lists.
    pub fn server_state(&self) -> Option<ServerStateView> {
        let node = self.result()?;
        decode_server_state(&self.graph, node)
    }

    /// Read JBoss's negotiated clientLeasePeriod from the nested response
    /// returned by the initial $PING$ bootstrap invocation.
    pub fn negotiated_lease_period_ms(&self) -> Option<i64> {
        let nested_node = self.result()?;
        let nested = decode_invocation_response(&self.graph, nested_node).ok()?;
        if nested.is_exception {
            return None;
        }
        let payload = nested.payload?;
        let period_node = java_hash_map_value(&self.graph, payload, "clientLeasePeriod")?;
        boxed_java_long(&self.graph, period_node)
    }
}

/// The callback lease established by JBoss Remoting's $PING$ protocol.
///
/// XMage's pinned server configuration sets leasePeriod=5000 ms. The initial
/// ping may negotiate a different value; construct this from its response
/// using from_bootstrap_response so the timer follows the server value.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct CallbackLease {
    lease_session_id: String,
    lease_pinger_id: String,
    callback_session_id: String,
    lease_period_ms: i64,
    callback_config: Vec<(String, String)>,
}

const DEFAULT_CALLBACK_LEASE_PERIOD_MS: i64 = 5_000;
const CALLBACK_LEASE_CONFIG: &[(&str, &str)] = &[
    ("maxNumThreadsOneway", "10"),
    ("generalizeSocketException", "true"),
    ("enableLease", "true"),
    ("useClientConnectionIdentity", "true"),
    ("writeTimeout", "10000"),
    ("validatorPingTimeout", "3000"),
    ("validatorPingPeriod", "4000"),
    ("numberOfCallRetries", "1"),
];

impl CallbackLease {
    pub fn new(
        lease_session_id: impl Into<String>,
        lease_pinger_id: impl Into<String>,
        callback_session_id: impl Into<String>,
        lease_period_ms: i64,
    ) -> Self {
        let lease_period_ms = if lease_period_ms > 0 {
            lease_period_ms
        } else {
            DEFAULT_CALLBACK_LEASE_PERIOD_MS
        };
        Self {
            lease_session_id: lease_session_id.into(),
            lease_pinger_id: lease_pinger_id.into(),
            callback_session_id: callback_session_id.into(),
            lease_period_ms,
            callback_config: CALLBACK_LEASE_CONFIG
                .iter()
                .map(|(key, value)| ((*key).to_owned(), (*value).to_owned()))
                .collect(),
        }
    }

    pub fn from_bootstrap_response(
        lease_session_id: impl Into<String>,
        lease_pinger_id: impl Into<String>,
        callback_session_id: impl Into<String>,
        response: &RpcResponse,
    ) -> Self {
        let negotiated = response
            .negotiated_lease_period_ms()
            .filter(|period| *period > 0)
            .unwrap_or(DEFAULT_CALLBACK_LEASE_PERIOD_MS);
        Self::new(
            lease_session_id,
            lease_pinger_id,
            callback_session_id,
            negotiated,
        )
    }

    pub fn lease_session_id(&self) -> &str {
        &self.lease_session_id
    }

    pub fn lease_pinger_id(&self) -> &str {
        &self.lease_pinger_id
    }

    pub fn callback_session_id(&self) -> &str {
        &self.callback_session_id
    }

    pub fn lease_period_ms(&self) -> i64 {
        self.lease_period_ms
    }

    /// Match the stock JBoss client policy: never schedule faster than 1 s,
    /// and otherwise renew once per server-negotiated lease period.
    pub fn renewal_interval(&self) -> Duration {
        Duration::from_millis(self.lease_period_ms.max(1_000) as u64)
    }

    fn callback_config(&self) -> &[(String, String)] {
        &self.callback_config
    }
}

fn java_hash_map_value(graph: &ObjectGraph, map_node: NodeId, key: &str) -> Option<NodeId> {
    let ValueNode::Object { class_data } = graph.node(map_node)? else {
        return None;
    };
    let map_data = class_data.iter().find(|data| {
        graph
            .class(data.class)
            .is_some_and(|descriptor| descriptor.name == "java.util.HashMap")
    })?;
    let mut items = map_data.custom_data.iter();
    while let Some(item) = items.next() {
        let CustomData::Value(key_node) = item else {
            continue;
        };
        let Some(CustomData::Value(value_node)) = items.next() else {
            return None;
        };
        let Some(ValueNode::String(key_value)) = graph.node(*key_node) else {
            continue;
        };
        if key_value.try_to_string().as_deref() == Some(key) {
            return Some(*value_node);
        }
    }
    None
}

fn boxed_java_long(graph: &ObjectGraph, node: NodeId) -> Option<i64> {
    let ValueNode::Object { class_data } = graph.node(node)? else {
        return None;
    };
    for data in class_data.iter().rev() {
        let descriptor = graph.class(data.class)?;
        if descriptor.name != "java.lang.Long" {
            continue;
        }
        for (field, value) in descriptor.fields.iter().zip(&data.fields) {
            if field.name == "value"
                && let FieldValue::Primitive(PrimitiveValue::Long(value)) = value
            {
                return Some(*value);
            }
        }
    }
    None
}

fn boxed_java_boolean(graph: &ObjectGraph, node: NodeId) -> Option<bool> {
    let ValueNode::Object { class_data } = graph.node(node)? else {
        return None;
    };
    for data in class_data.iter().rev() {
        let descriptor = graph.class(data.class)?;
        if descriptor.name != "java.lang.Boolean" {
            continue;
        }
        for (field, value) in descriptor.fields.iter().zip(&data.fields) {
            if field.name == "value"
                && let FieldValue::Primitive(PrimitiveValue::Boolean(value)) = value
            {
                return Some(*value);
            }
        }
    }
    None
}

/// The Java MageVersion DTO sent during XMage login. This is deliberately
/// separate from the protocol transport session ID and contains only the
/// version fields serialized into mage.utils.MageVersion.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct ClientMageVersion {
    pub major: i32,
    pub minor: i32,
    pub release: i32,
    pub build_time: String,
    pub release_info: String,
}

impl ClientMageVersion {
    pub fn new(
        major: i32,
        minor: i32,
        release: i32,
        build_time: impl Into<String>,
        release_info: impl Into<String>,
    ) -> Self {
        Self {
            major,
            minor,
            release,
            build_time: build_time.into(),
            release_info: release_info.into(),
        }
    }
}

impl ClientMageVersion {
    /// Match MageVersion.toString() for the pinned server, which includes the
    /// build-time suffix when buildTime is non-empty.
    pub fn user_data_version_string(&self) -> String {
        let mut value = format!(
            "{}.{}.{}-{}",
            self.major, self.minor, self.release, self.release_info
        );
        if !self.build_time.is_empty() {
            value.push_str(" (build: ");
            value.push_str(&self.build_time);
            value.push(')');
        }
        value
    }

    /// Mirrors MageVersion.compareTo from the pinned server: numeric release
    /// fields and the strict release qualifier must match; buildTime is ignored.
    pub fn is_compatible_with(&self, server: &Self) -> bool {
        self.major == server.major
            && self.minor == server.minor
            && self.release == server.release
            && self.release_info == server.release_info
    }
}

/// Typed choice metadata exposed by mage.view.GameTypeView.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct GameTypeOption {
    pub name: String,
    pub min_players: i32,
    pub max_players: i32,
    pub num_teams: i32,
    pub players_per_team: i32,
    pub use_attack_option: bool,
    pub use_range: bool,
}

/// Typed tournament/draft choice metadata exposed by TournamentTypeView.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct TournamentTypeOption {
    pub name: String,
    pub cube_booster: bool,
    pub draft: bool,
    pub elimination: bool,
    pub jumpstart: bool,
    pub limited: bool,
    pub max_players: i32,
    pub min_players: i32,
    pub num_boosters: i32,
    pub random: bool,
    pub reshuffled: bool,
    pub rich_man: bool,
}

/// Typed portion of mage.interfaces.ServerState. Complex Java collections
/// are also retained as NodeIds into the associated RpcResponse.graph, so
/// callers can inspect fields not represented by these stable view structs.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct ServerStateView {
    pub cards_content_version: i64,
    pub expansions_content_version: i64,
    pub test_mode: bool,
    pub deck_types: Vec<String>,
    pub draft_cubes: Vec<String>,
    pub game_types: Option<NodeId>,
    pub game_type_options: Option<Vec<GameTypeOption>>,
    pub player_types: Option<NodeId>,
    /// Enum constant names are strings to retain forward compatibility.
    pub player_type_names: Option<Vec<String>>,
    pub tournament_types: Option<NodeId>,
    pub tournament_type_options: Option<Vec<TournamentTypeOption>>,
    pub version: ClientMageVersion,
}

fn object_field<'a>(
    graph: &'a ObjectGraph,
    node: NodeId,
    class_name: &str,
    field_name: &str,
) -> Option<&'a FieldValue> {
    let ValueNode::Object { class_data } = graph.node(node)? else {
        return None;
    };
    for data in class_data.iter().rev() {
        let descriptor = graph.class(data.class)?;
        if descriptor.name != class_name {
            continue;
        }
        let index = descriptor
            .fields
            .iter()
            .position(|field| field.name == field_name)?;
        return data.fields.get(index);
    }
    None
}

fn reference_field(
    graph: &ObjectGraph,
    node: NodeId,
    class_name: &str,
    field_name: &str,
) -> Option<NodeId> {
    match object_field(graph, node, class_name, field_name)? {
        FieldValue::Reference(value) => *value,
        FieldValue::Primitive(_) => None,
    }
}

fn primitive_long(
    graph: &ObjectGraph,
    node: NodeId,
    class_name: &str,
    field_name: &str,
) -> Option<i64> {
    match object_field(graph, node, class_name, field_name)? {
        FieldValue::Primitive(PrimitiveValue::Long(value)) => Some(*value),
        _ => None,
    }
}

fn primitive_bool(
    graph: &ObjectGraph,
    node: NodeId,
    class_name: &str,
    field_name: &str,
) -> Option<bool> {
    match object_field(graph, node, class_name, field_name)? {
        FieldValue::Primitive(PrimitiveValue::Boolean(value)) => Some(*value),
        _ => None,
    }
}

fn primitive_int(
    graph: &ObjectGraph,
    node: NodeId,
    class_name: &str,
    field_name: &str,
) -> Option<i32> {
    match object_field(graph, node, class_name, field_name)? {
        FieldValue::Primitive(PrimitiveValue::Int(value)) => Some(*value),
        _ => None,
    }
}

fn string_field(
    graph: &ObjectGraph,
    node: NodeId,
    class_name: &str,
    field_name: &str,
) -> Option<String> {
    let value_node = reference_field(graph, node, class_name, field_name)?;
    match graph.node(value_node)? {
        ValueNode::String(value) => value.try_to_string(),
        _ => None,
    }
}

fn string_array(graph: &ObjectGraph, node: NodeId) -> Option<Vec<String>> {
    let ValueNode::Array {
        elements: ArrayElements::References(values),
        ..
    } = graph.node(node)?
    else {
        return None;
    };
    values
        .iter()
        .map(|value| {
            let node = (*value)?;
            match graph.node(node)? {
                ValueNode::String(value) => value.try_to_string(),
                _ => None,
            }
        })
        .collect()
}

fn java_collection_values(graph: &ObjectGraph, node: NodeId) -> Option<Vec<NodeId>> {
    let ValueNode::Object { class_data } = graph.node(node)? else {
        return None;
    };
    let collection_data = class_data.iter().find(|data| {
        graph.class(data.class).is_some_and(|descriptor| {
            matches!(
                descriptor.name.as_str(),
                "java.util.ArrayList" | "java.util.LinkedList" | "java.util.Vector"
            )
        })
    })?;
    let mut values = Vec::new();
    for item in &collection_data.custom_data {
        if let CustomData::Value(value) = item {
            values.push(*value);
        }
    }
    Some(values)
}

fn decode_game_type(graph: &ObjectGraph, node: NodeId) -> Option<GameTypeOption> {
    const CLASS: &str = "mage.view.GameTypeView";
    Some(GameTypeOption {
        name: string_field(graph, node, CLASS, "name")?,
        min_players: primitive_int(graph, node, CLASS, "minPlayers")?,
        max_players: primitive_int(graph, node, CLASS, "maxPlayers")?,
        num_teams: primitive_int(graph, node, CLASS, "numTeams")?,
        players_per_team: primitive_int(graph, node, CLASS, "playersPerTeam")?,
        use_attack_option: primitive_bool(graph, node, CLASS, "useAttackOption")?,
        use_range: primitive_bool(graph, node, CLASS, "useRange")?,
    })
}

fn decode_game_types(graph: &ObjectGraph, node: NodeId) -> Option<Vec<GameTypeOption>> {
    java_collection_values(graph, node)?
        .iter()
        .map(|value| decode_game_type(graph, *value))
        .collect()
}

fn decode_tournament_type(graph: &ObjectGraph, node: NodeId) -> Option<TournamentTypeOption> {
    const CLASS: &str = "mage.view.TournamentTypeView";
    Some(TournamentTypeOption {
        name: string_field(graph, node, CLASS, "name")?,
        cube_booster: primitive_bool(graph, node, CLASS, "cubeBooster")?,
        draft: primitive_bool(graph, node, CLASS, "draft")?,
        elimination: primitive_bool(graph, node, CLASS, "elimination")?,
        jumpstart: primitive_bool(graph, node, CLASS, "jumpstart")?,
        limited: primitive_bool(graph, node, CLASS, "limited")?,
        max_players: primitive_int(graph, node, CLASS, "maxPlayers")?,
        min_players: primitive_int(graph, node, CLASS, "minPlayers")?,
        num_boosters: primitive_int(graph, node, CLASS, "numBoosters")?,
        random: primitive_bool(graph, node, CLASS, "random")?,
        reshuffled: primitive_bool(graph, node, CLASS, "reshuffled")?,
        rich_man: primitive_bool(graph, node, CLASS, "richMan")?,
    })
}

fn decode_tournament_types(graph: &ObjectGraph, node: NodeId) -> Option<Vec<TournamentTypeOption>> {
    java_collection_values(graph, node)?
        .iter()
        .map(|value| decode_tournament_type(graph, *value))
        .collect()
}

fn decode_enum_array(graph: &ObjectGraph, node: NodeId) -> Option<Vec<String>> {
    let ValueNode::Array {
        elements: ArrayElements::References(values),
        ..
    } = graph.node(node)?
    else {
        return None;
    };
    values
        .iter()
        .map(|value| {
            let node = (*value)?;
            match graph.node(node)? {
                ValueNode::Enum { constant, .. } => constant.try_to_string(),
                _ => None,
            }
        })
        .collect()
}

fn decode_mage_version(graph: &ObjectGraph, node: NodeId) -> Option<ClientMageVersion> {
    const CLASS: &str = "mage.utils.MageVersion";
    Some(ClientMageVersion {
        major: primitive_int(graph, node, CLASS, "major")?,
        minor: primitive_int(graph, node, CLASS, "minor")?,
        release: primitive_int(graph, node, CLASS, "release")?,
        build_time: string_field(graph, node, CLASS, "buildTime")?,
        release_info: string_field(graph, node, CLASS, "releaseInfo")?,
    })
}

fn decode_server_state(graph: &ObjectGraph, node: NodeId) -> Option<ServerStateView> {
    const CLASS: &str = "mage.interfaces.ServerState";
    let deck_types_node = reference_field(graph, node, CLASS, "deckTypes")?;
    let draft_cubes_node = reference_field(graph, node, CLASS, "draftCubes")?;
    let version_node = reference_field(graph, node, CLASS, "version")?;
    let game_types = reference_field(graph, node, CLASS, "gameTypes");
    let player_types = reference_field(graph, node, CLASS, "playerTypes");
    let tournament_types = reference_field(graph, node, CLASS, "tournamentTypes");
    Some(ServerStateView {
        cards_content_version: primitive_long(graph, node, CLASS, "cardsContentVersion")?,
        expansions_content_version: primitive_long(graph, node, CLASS, "expansionsContentVersion")?,
        test_mode: primitive_bool(graph, node, CLASS, "testMode")?,
        deck_types: string_array(graph, deck_types_node)?,
        draft_cubes: string_array(graph, draft_cubes_node)?,
        game_types,
        game_type_options: game_types.and_then(|value| decode_game_types(graph, value)),
        player_types,
        player_type_names: player_types.and_then(|value| decode_enum_array(graph, value)),
        tournament_types,
        tournament_type_options: tournament_types
            .and_then(|value| decode_tournament_types(graph, value)),
        version: decode_mage_version(graph, version_node)?,
    })
}

/// One primary MageServer request/response socket.
///
/// All calls require a mutable borrow, guaranteeing that only one RPC is in
/// flight on this connection. Pooling and multiplexing are deliberately
/// separate.
pub struct MageServerRpcSession {
    connection: RemotingConnection,
    session_id: String,
    request_metadata: Vec<(String, String)>,
}

impl MageServerRpcSession {
    /// Attach an already-handshaken connection to an existing XMage session.
    pub fn new(connection: RemotingConnection, session_id: impl Into<String>) -> Self {
        let request_metadata = DEFAULT_REQUEST_METADATA
            .iter()
            .map(|(key, value)| ((*key).to_owned(), (*value).to_owned()))
            .collect();
        Self {
            connection,
            session_id: session_id.into(),
            request_metadata,
        }
    }

    pub fn with_request_metadata(
        connection: RemotingConnection,
        session_id: impl Into<String>,
        request_metadata: Vec<(String, String)>,
    ) -> Self {
        Self {
            connection,
            session_id: session_id.into(),
            request_metadata,
        }
    }

    pub fn session_id(&self) -> &str {
        &self.session_id
    }

    pub fn peer_addr(&self) -> Option<SocketAddr> {
        self.connection.peer_addr()
    }

    pub fn set_read_timeout(&self, timeout: Option<Duration>) -> std::io::Result<()> {
        self.connection.set_read_timeout(timeout)
    }

    pub fn set_write_timeout(&self, timeout: Option<Duration>) -> std::io::Result<()> {
        self.connection.set_write_timeout(timeout)
    }

    /// Invoke a MageServer method using the pinned generated method signature.
    /// Use call_with_builder when arguments include a DTO node created by the
    /// same InvocationBuilder (for example MageVersion during connectUser).
    pub fn call(
        &mut self,
        method_name: &str,
        parameters: &[RpcArgument],
    ) -> Result<RpcResponse, RpcError> {
        self.call_with_builder(InvocationBuilder::new(), method_name, parameters)
    }

    /// Invoke a method with a caller-prepared builder so complex Java DTO
    /// arguments can be created and referenced in the same object graph.
    pub fn call_with_builder(
        &mut self,
        builder: InvocationBuilder,
        method_name: &str,
        parameters: &[RpcArgument],
    ) -> Result<RpcResponse, RpcError> {
        let message = builder.build_mage_server_call_from_catalog(
            method_name,
            parameters,
            &self.session_id,
            &self.request_metadata,
        )?;
        // Validate against the existing session string in-place. Cloning the
        // UUID-sized ID here used to allocate once for every ordinary RPC.
        self.exchange(message, ExpectedSessionId::Current)
    }

    /// Invoke the pinned MageServer.connectUser method. transport_session_id is the JBoss InvocationRequest session stored by this RPC connection;
    /// player_session_id is the separate XMage session passed as connectUser's
    /// third Java argument. restore_session_id and user_id_str preserve caller
    /// nullability exactly. A successful RPC result is read with
    /// RpcResponse::result_boolean; server exceptions remain in the response.
    pub fn connect_user(
        &mut self,
        username: &str,
        password: &str,
        player_session_id: &str,
        restore_session_id: Option<&str>,
        version: &ClientMageVersion,
        user_id_str: Option<&str>,
    ) -> Result<RpcResponse, RpcError> {
        let mut builder = InvocationBuilder::new();
        let version_node = builder.add_mage_version(
            version.major,
            version.minor,
            version.release,
            &version.build_time,
            &version.release_info,
        )?;
        let parameters = [
            RpcArgument::String(username.to_owned()),
            RpcArgument::String(password.to_owned()),
            RpcArgument::String(player_session_id.to_owned()),
            restore_session_id.map_or(RpcArgument::Null, |value| {
                RpcArgument::String(value.to_owned())
            }),
            RpcArgument::Existing(version_node),
            user_id_str.map_or(RpcArgument::Null, |value| {
                RpcArgument::String(value.to_owned())
            }),
        ];
        self.call_with_builder(builder, "connectUser", &parameters)
    }

    /// Send the stock UserData preference DTO after successful connectUser
    /// and ServerState version validation. The separate user_id_str parameter
    /// is passed exactly as supplied and is not inferred from UserData.user_id_str.
    pub fn connect_set_user_data(
        &mut self,
        player_session_id: &str,
        user_data: &MageUserData,
        client_version: &str,
        user_id_str: Option<&str>,
    ) -> Result<RpcResponse, RpcError> {
        let mut builder = InvocationBuilder::new();
        let user_data_node = builder.add_user_data(user_data)?;
        let parameters = [
            RpcArgument::String(player_session_id.to_owned()),
            RpcArgument::Existing(user_data_node),
            RpcArgument::String(client_version.to_owned()),
            user_id_str.map_or(RpcArgument::Null, |value| {
                RpcArgument::String(value.to_owned())
            }),
        ];
        self.call_with_builder(builder, "connectSetUserData", &parameters)
    }

    /// Fetch the server's compatibility and lobby metadata after connectUser.
    /// Complex list DTOs remain available in the returned response graph; the
    /// typed view decodes version/content flags and string arrays.
    pub fn get_server_state(&mut self) -> Result<(RpcResponse, ServerStateView), RpcError> {
        let response = self.call("getServerState", &[])?;
        if response.is_exception() {
            return Err(RpcError::ServerException {
                operation: "getServerState",
                response: Box::new(response),
            });
        }
        let state = response
            .server_state()
            .ok_or(RpcError::InvalidServerState)?;
        Ok((response, state))
    }

    /// Start a stock-order XMage user session on an established primary RPC
    /// connection. Callback listener registration happens before connectUser,
    /// matching the Java SessionImpl startup lifecycle. The server creates an
    /// action-4 callback socket lazily when it has a callback to deliver; login
    /// must not wait for that first callback.
    ///
    /// callback_session_id must equal UserLoginRequest.player_session_id:
    /// SessionImpl passes the JBoss callback Client session ID to all three
    /// MageServer login calls. The caller's normal poll loop handles
    /// CREATE_CALLBACK_SOCKET after startup. On failure, this method removes
    /// the listener only while the primary RPC stream remains synchronized;
    /// otherwise it closes the primary and local callback sockets and leaves
    /// server cleanup to lease expiry.
    pub fn login_user_with_callback_transport(
        &mut self,
        config: CallbackTransportConfig,
        request: UserLoginRequest<'_>,
    ) -> Result<ConnectedUserSession, UserSessionStartError> {
        if config.callback_session_id != request.player_session_id {
            return Err(UserSessionStartError {
                failure: UserSessionStartFailure::CallbackSessionIdMismatch,
                cleanup_error: None,
            });
        }

        let (mut callback_transport, callback_registration) =
            match self.establish_callback_transport(config) {
                Ok(connected) => connected,
                Err(error) => {
                    if error.has_ambiguous_primary_exchange() {
                        self.connection.shutdown();
                    }
                    return Err(UserSessionStartError {
                        failure: UserSessionStartFailure::CallbackRegistration(Box::new(error)),
                        cleanup_error: None,
                    });
                }
            };

        // SessionImpl uses the callback client's JBoss session ID for all
        // subsequent MageServer calls. Save the previous ID so failed login
        // plus listener cleanup can roll the primary session back cleanly.
        let previous_session_id =
            std::mem::replace(&mut self.session_id, request.player_session_id.to_owned());
        match self.login_user(request) {
            Ok(login) => Ok(ConnectedUserSession {
                callback_transport,
                callback_registration,
                login,
            }),
            Err(error) => {
                let login_ambiguous = error.has_ambiguous_primary_exchange();
                let cleanup_error = if login_ambiguous {
                    // The preceding login exchange may still produce a response.
                    // Close only local sockets; do not put removeListener onto the
                    // same stream and risk consuming the login response.
                    callback_transport.shutdown();
                    None
                } else {
                    self.close_callback_transport(callback_transport)
                        .err()
                        .map(Box::new)
                };
                let cleanup_ambiguous = cleanup_error
                    .as_deref()
                    .is_some_and(RpcError::has_ambiguous_primary_exchange);
                if login_ambiguous || cleanup_ambiguous {
                    // Never let a later caller put another request behind a
                    // response whose matching RPC is no longer known.
                    self.connection.shutdown();
                }
                self.session_id = previous_session_id;
                Err(UserSessionStartError {
                    failure: UserSessionStartFailure::Login(Box::new(error)),
                    cleanup_error,
                })
            }
        }
    }

    /// Reconnect after the primary RPC socket has been lost, discard the
    /// stale local callback transport, and perform a fresh callback-first
    /// user startup on a new primary TCP connection.
    ///
    /// This does not retry credentials or retain them across calls: the caller
    /// supplies a fresh UserLoginRequest. The old callback sockets are closed
    /// locally; because the primary socket is presumed lost, removeListener
    /// cannot be sent and the server-side lease is left to expire normally.
    pub fn reconnect_user_session_after_primary_loss(
        &mut self,
        primary_config: MageServerConnectionConfig,
        mut old_callback_transport: CallbackTransport,
        callback_config: CallbackTransportConfig,
        request: UserLoginRequest<'_>,
    ) -> Result<ConnectedUserSession, UserSessionStartError> {
        old_callback_transport.shutdown();

        if callback_config.callback_session_id != request.player_session_id {
            return Err(UserSessionStartError {
                failure: UserSessionStartFailure::CallbackSessionIdMismatch,
                cleanup_error: None,
            });
        }

        let connection = match RemotingConnection::connect(
            primary_config.address,
            primary_config.connect_timeout,
            primary_config.io_timeout,
            primary_config.decode_limits,
        ) {
            Ok(connection) => connection,
            Err(error) => {
                self.connection.shutdown();
                return Err(UserSessionStartError {
                    failure: UserSessionStartFailure::PrimaryConnection(Box::new(
                        RpcError::Connection(error),
                    )),
                    cleanup_error: None,
                });
            }
        };

        // The callback client's new JBoss session ID becomes the primary
        // request identity for the entire post-bootstrap MageServer session.
        self.connection = connection;
        self.session_id = callback_config.callback_session_id.clone();

        self.login_user_with_callback_transport(callback_config, request)
    }

    /// Perform the stock XMage user-login sequence on this serialized RPC
    /// connection: connectUser, getServerState/version validation, then
    /// connectSetUserData. Admin login and callback setup remain separate.
    pub fn login_user(
        &mut self,
        request: UserLoginRequest<'_>,
    ) -> Result<UserLoginResult, RpcError> {
        let connect_user_response = self.connect_user(
            request.username,
            request.password,
            request.player_session_id,
            request.restore_session_id,
            request.version,
            request.user_id_str,
        )?;
        if connect_user_response.is_exception() {
            return Err(RpcError::ServerException {
                operation: "connectUser",
                response: Box::new(connect_user_response),
            });
        }
        match connect_user_response.result_boolean() {
            Some(true) => {}
            Some(false) => return Err(RpcError::AuthenticationRejected),
            None => {
                return Err(RpcError::InvalidBooleanResult {
                    operation: "connectUser",
                });
            }
        }

        let (server_state_response, server_state) =
            self.get_compatible_server_state(request.version)?;
        let user_data_response = self.connect_set_user_data(
            request.player_session_id,
            request.user_data,
            &request.version.user_data_version_string(),
            request.user_id_str,
        )?;
        if user_data_response.is_exception() {
            return Err(RpcError::ServerException {
                operation: "connectSetUserData",
                response: Box::new(user_data_response),
            });
        }
        let user_data_accepted = user_data_response.result_boolean();

        Ok(UserLoginResult {
            connect_user_response,
            server_state_response,
            server_state,
            user_data_response,
            user_data_accepted,
        })
    }

    /// Fetch ServerState and enforce the same release comparison used by the
    /// stock MageVersion.compareTo implementation.
    pub fn get_compatible_server_state(
        &mut self,
        client_version: &ClientMageVersion,
    ) -> Result<(RpcResponse, ServerStateView), RpcError> {
        let (response, state) = self.get_server_state()?;
        if !client_version.is_compatible_with(&state.version) {
            return Err(RpcError::VersionMismatch {
                expected: Box::new(client_version.clone()),
                actual: Box::new(state.version.clone()),
            });
        }
        Ok((response, state))
    }

    /// Invoke a JBoss internal method such as getSecondaryInvokerLocator or
    /// addListener. These are not methods on mage.interfaces.MageServer.
    pub fn call_internal(
        &mut self,
        method_name: &str,
        parameters: &[RpcArgument],
        request_session_id: Option<&str>,
        subsystem: Option<&str>,
        request_metadata: &[(String, String)],
    ) -> Result<RpcResponse, RpcError> {
        let message = InvocationBuilder::new().build_internal_invocation_request(
            method_name,
            parameters,
            request_session_id,
            subsystem,
            request_metadata,
        )?;
        self.exchange(
            message,
            request_session_id.map_or(ExpectedSessionId::None, ExpectedSessionId::Explicit),
        )
    }

    /// Send JBoss session control strings such as $PING$ and $DISCONNECT$.
    pub fn call_string_argument(
        &mut self,
        argument: &str,
        request_session_id: Option<&str>,
        subsystem: Option<&str>,
        request_metadata: &[(String, String)],
    ) -> Result<RpcResponse, RpcError> {
        let message = InvocationBuilder::new().build_string_argument_request(
            argument,
            request_session_id,
            subsystem,
            request_metadata,
        )?;
        self.exchange(
            message,
            request_session_id.map_or(ExpectedSessionId::None, ExpectedSessionId::Explicit),
        )
    }

    /// Ask the server for the secondary Bisocket locator. The raw response
    /// graph is retained alongside the typed locator view.
    pub fn discover_secondary_locator(
        &mut self,
    ) -> Result<(RpcResponse, InvokerLocatorView), RpcError> {
        let response = self.call_internal("getSecondaryInvokerLocator", &[], None, None, &[])?;
        let result = response.result().ok_or_else(|| {
            RpcError::Wire(WireError::MissingField {
                class: "org.jboss.remoting.InvocationResponse".into(),
                field: "result".into(),
            })
        })?;
        let locator = decode_invoker_locator(&response.graph, result)?;
        Ok((response, locator))
    }

    /// Begin the callback invoker lease using the stock client's $PING$ request
    /// shape. Full ClientHolder lease renewals and scheduling are separate.
    pub fn establish_callback_lease(
        &mut self,
        lease_session_id: &str,
        lease_pinger_id: &str,
        timestamp_ms: u128,
    ) -> Result<RpcResponse, RpcError> {
        let timestamp = timestamp_ms.to_string();
        let metadata = vec![
            ("leasePingerId".to_owned(), lease_pinger_id.to_owned()),
            ("timeStamp".to_owned(), timestamp),
            ("timeout".to_owned(), "30000".to_owned()),
        ];
        self.call_string_argument("$PING$", Some(lease_session_id), None, &metadata)
    }

    /// Renew an established callback lease with the nested ClientHolder value
    /// required by JBoss Remoting. The caller owns timer scheduling; use the
    /// lease's renewal_interval and pass a fresh Unix timestamp for each ping.
    pub fn renew_callback_lease(
        &mut self,
        lease: &CallbackLease,
        timestamp_ms: u128,
    ) -> Result<RpcResponse, RpcError> {
        let message = InvocationBuilder::new().build_lease_ping_request(
            lease.lease_session_id(),
            lease.lease_pinger_id(),
            timestamp_ms,
            lease.callback_session_id(),
            lease.lease_period_ms(),
            lease.callback_config(),
        )?;
        self.exchange(
            message,
            ExpectedSessionId::Explicit(lease.lease_session_id()),
        )
    }

    /// Orderly server-side lease shutdown. Remove the callback listener first,
    /// close the caller-owned Bisocket sockets, then call this method to detach
    /// the callback ClientHolder and finally release the invoker lease.
    pub fn disconnect_callback_lease(
        &mut self,
        lease: &CallbackLease,
    ) -> Result<(RpcResponse, RpcResponse), RpcError> {
        let detach = InvocationBuilder::new().build_callback_holder_disconnect_request(
            lease.lease_session_id(),
            lease.callback_session_id(),
            lease.lease_period_ms(),
            lease.callback_config(),
        )?;
        let holder_response = self.exchange(
            detach,
            ExpectedSessionId::Explicit(lease.lease_session_id()),
        )?;

        let disconnect =
            InvocationBuilder::new().build_lease_disconnect_request(lease.lease_session_id())?;
        let lease_response = self.exchange(
            disconnect,
            ExpectedSessionId::Explicit(lease.lease_session_id()),
        )?;

        Ok((holder_response, lease_response))
    }

    /// Establish the raw action-2 control socket, register the callback
    /// listener through the primary RPC connection, and retain the transport
    /// for server-requested action-4 callback sockets.
    ///
    /// Registration is performed only after the control socket identifies
    /// itself with the same listener ID. The returned transport owns the
    /// control socket; call close_callback_transport to removeListener before
    /// closing the local sockets.
    pub fn establish_callback_transport(
        &mut self,
        config: CallbackTransportConfig,
    ) -> Result<(CallbackTransport, CallbackTransportRegistration), RpcError> {
        let mut transport = CallbackTransport::connect(config)?;
        match self.register_callback_listener(
            transport.listener_id(),
            transport.callback_host(),
            transport.callback_port(),
            transport.callback_session_id(),
        ) {
            Ok((add_listener_response, stream_open_response)) => {
                transport.set_listener_registered(true);
                Ok((
                    transport,
                    CallbackTransportRegistration {
                        add_listener_response,
                        stream_open_response,
                    },
                ))
            }
            Err(error) => {
                transport.shutdown();
                Err(error)
            }
        }
    }

    /// Recover an established callback transport after its action-2 control
    /// socket is no longer usable. Reconnect the control socket using the
    /// existing listener identity; the server will request a replacement
    /// action-4 callback socket on that listener.
    ///
    /// Do not call removeListener/addListener here: XMage's server removes the
    /// authenticated player session from SessionManager on removeListener, and
    /// addListener recreates only an empty transport Session. Reusing that flow
    /// would make subsequent room/game RPCs run as an unauthenticated session.
    /// The dispatcher and message cursor remain owned by the same transport.
    pub fn recover_callback_transport(
        &mut self,
        transport: &mut CallbackTransport,
    ) -> Result<(), RpcError> {
        if self.session_id() != transport.callback_session_id() {
            return Err(RpcError::SessionIdMismatch {
                expected: self.session_id().to_owned(),
                actual: Some(transport.callback_session_id().to_owned()),
            });
        }
        transport.reconnect_control()?;
        if let Err(error) = self.open_callback_stream(transport.callback_session_id()) {
            if error.has_ambiguous_primary_exchange() {
                transport.shutdown();
            }
            return Err(error);
        }
        Ok(())
    }

    /// Remove a registered callback listener before closing its control and
    /// callback sockets. The transport is consumed even when removal fails so
    /// local resources cannot accidentally remain active after this call.
    pub fn close_callback_transport(
        &mut self,
        mut transport: CallbackTransport,
    ) -> Result<RpcResponse, RpcError> {
        let removal =
            self.remove_callback_listener(transport.listener_id(), transport.callback_session_id());
        transport.shutdown();
        let response = removal?;
        if response.is_exception() {
            return Err(RpcError::ServerException {
                operation: "removeListener",
                response: Box::new(response),
            });
        }
        Ok(response)
    }

    /// Re-open the empty CALLBACK stream for an already-registered listener.
    /// This is required after reconnecting the action-2 control socket so XMage
    /// creates a fresh action-4 callback socket. It deliberately does not call
    /// addListener: the existing server SessionManager entry owns the login.
    pub fn open_callback_stream(
        &mut self,
        callback_session_id: &str,
    ) -> Result<RpcResponse, RpcError> {
        if self.session_id() != callback_session_id {
            return Err(RpcError::SessionIdMismatch {
                expected: self.session_id().to_owned(),
                actual: Some(callback_session_id.to_owned()),
            });
        }
        let request =
            InvocationBuilder::new().build_callback_stream_open_request(callback_session_id)?;
        let response = self.exchange(
            request,
            ExpectedSessionId::Explicit(callback_session_id),
        )?;
        if response.is_exception() {
            return Err(RpcError::ServerException {
                operation: "reopen callback stream",
                response: Box::new(response),
            });
        }
        Ok(response)
    }

    /// Register the client callback listener after the caller has already
    /// connected the raw action-2 Bisocket control socket using this listener ID.
    ///
    /// The method sends the stock addListener request with a callback InvokerLocator,
    /// then the follow-up empty CALLBACK request that starts the Java object stream.
    /// The control socket and callback sockets remain owned by the caller.
    pub fn register_callback_listener(
        &mut self,
        listener_id: &str,
        callback_host: &str,
        callback_port: u16,
        callback_session_id: &str,
    ) -> Result<(RpcResponse, RpcResponse), RpcError> {
        let add_listener = InvocationBuilder::new().build_add_listener_request(
            listener_id,
            callback_host,
            callback_port,
            callback_session_id,
        )?;
        let add_listener_response = self.exchange(
            add_listener,
            ExpectedSessionId::Explicit(callback_session_id),
        )?;
        if add_listener_response.is_exception() {
            return Err(RpcError::ServerException {
                operation: "addListener",
                response: Box::new(add_listener_response),
            });
        }

        let open_stream =
            InvocationBuilder::new().build_callback_stream_open_request(callback_session_id)?;
        // A transport error here leaves the primary request/response stream
        // ambiguous; do not issue another RPC that could consume a late response
        // as though it belonged to removeListener.
        let stream_open_response = self
            .exchange(
                open_stream,
                ExpectedSessionId::Explicit(callback_session_id),
            )
            .map_err(|failure| RpcError::CallbackRegistrationIncomplete {
                operation: "open callback stream",
                failure: Box::new(failure),
            })?;
        if stream_open_response.is_exception() {
            let failure = RpcError::ServerException {
                operation: "open callback stream",
                response: Box::new(stream_open_response),
            };
            let cleanup = match self.remove_callback_listener(listener_id, callback_session_id) {
                Ok(response) if response.is_exception() => Some(RpcError::ServerException {
                    operation: "removeListener after callback stream-open failure",
                    response: Box::new(response),
                }),
                Ok(_) => None,
                Err(error) => Some(error),
            };
            if let Some(cleanup) = cleanup {
                return Err(RpcError::CallbackRegistrationCleanupFailed {
                    operation: "open callback stream",
                    failure: Box::new(failure),
                    cleanup: Box::new(cleanup),
                });
            }
            return Err(failure);
        }

        Ok((add_listener_response, stream_open_response))
    }

    /// Remove a previously registered callback listener. The caller is
    /// responsible for closing its control and callback sockets afterwards.
    pub fn remove_callback_listener(
        &mut self,
        listener_id: &str,
        callback_session_id: &str,
    ) -> Result<RpcResponse, RpcError> {
        let metadata = vec![("listenerId".to_owned(), listener_id.to_owned())];
        self.call_internal(
            "removeListener",
            &[],
            Some(callback_session_id),
            Some(CALLBACK_SUBSYSTEM),
            &metadata,
        )
    }

    fn exchange(
        &mut self,
        message: RemotingMessage,
        expected_session_id: ExpectedSessionId<'_>,
    ) -> Result<RpcResponse, RpcError> {
        let result = (|| {
            message.send(&mut self.connection)?;
            match self.connection.receive_record()? {
                RemotingRecord::Closing { .. } => Err(RpcError::ServerClosed),
                RemotingRecord::Message {
                    payload, decoded, ..
                } => {
                    let envelope = decode_invocation_response(&decoded.graph, payload)?;

                    let expected_session_id = match expected_session_id {
                        ExpectedSessionId::None => None,
                        ExpectedSessionId::Current => Some(self.session_id.as_str()),
                        ExpectedSessionId::Explicit(value) => Some(value),
                    };
                    if let Some(expected) = expected_session_id
                        && envelope.session_id.as_deref() != Some(expected)
                    {
                        return Err(RpcError::SessionIdMismatch {
                            expected: expected.to_owned(),
                            actual: envelope.session_id.clone(),
                        });
                    }

                    Ok(RpcResponse {
                        graph: decoded.graph,
                        envelope,
                    })
                }
            }
        })();

        if result
            .as_ref()
            .is_err_and(RpcError::has_ambiguous_primary_exchange)
        {
            self.connection.shutdown();
        }
        result
    }

    /// Abruptly close the primary socket for the manual live-acceptance fault test.
    #[cfg(feature = "live-acceptance-fault-injection")]
    pub fn disconnect_primary_for_live_acceptance(&mut self) {
        self.connection.shutdown();
    }

    /// Send the JBoss closing marker and close this one primary RPC socket.
    pub fn close(&mut self) -> Result<(), RpcError> {
        let result = self.connection.send_closing().map_err(RpcError::from);
        self.connection.shutdown();
        result
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{Read, Write};
    use std::net::{Shutdown, TcpListener, TcpStream};
    use std::thread;
    use xmage_jboss_remoting::InvocationBuilder;

    fn limits() -> xmage_java_ser::DecodeLimits {
        xmage_java_ser::DecodeLimits::default()
    }

    #[test]
    fn ambiguous_login_response_skips_remove_listener_cleanup_rpc() {
        use std::io::Read;
        use std::net::TcpStream;

        fn read_action(stream: &mut TcpStream) -> (u8, String) {
            let mut header = [0u8; 3];
            stream.read_exact(&mut header).unwrap();
            let length = u16::from_be_bytes([header[1], header[2]]) as usize;
            let mut listener_id = vec![0u8; length];
            stream.read_exact(&mut listener_id).unwrap();
            (header[0], String::from_utf8(listener_id).unwrap())
        }

        let primary_listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let primary_address = primary_listener.local_addr().unwrap();
        let secondary_listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let secondary_address = secondary_listener.local_addr().unwrap();

        let primary_server = thread::spawn(move || {
            let (stream, _) = primary_listener.accept().unwrap();
            let mut connection =
                RemotingConnection::handshake(stream, Duration::from_secs(2), limits()).unwrap();
            connection.set_read_timeout(Some(Duration::from_secs(2))).unwrap();

            for expected in ["addListener", "open-stream", "connectUser"] {
                let RemotingRecord::Message { payload, decoded, .. } =
                    connection.receive_record().unwrap()
                else {
                    panic!("expected {expected} request");
                };
                let request =
                    xmage_jboss_remoting::decode_invocation_request(&decoded.graph, payload)
                        .unwrap();
                assert_eq!(request.session_id.as_deref(), Some("callback-session"));

                if expected == "open-stream" {
                    assert_eq!(request.subsystem.as_deref(), Some(CALLBACK_SUBSYSTEM));
                    assert!(request.argument.is_none());
                } else if expected == "addListener" {
                    assert_eq!(request.subsystem.as_deref(), Some(CALLBACK_SUBSYSTEM));
                    let invocation = xmage_jboss_remoting::decode_internal_invocation(
                        &decoded.graph,
                        request.argument.unwrap(),
                    )
                    .unwrap();
                    assert_eq!(invocation.method_name, "addListener");
                } else {
                    assert_eq!(
                        request.subsystem.as_deref(),
                        Some(xmage_jboss_remoting::MAGE_SUBSYSTEM)
                    );
                    let invocation = xmage_jboss_remoting::decode_name_based_invocation(
                        &decoded.graph,
                        request.argument.unwrap(),
                    )
                    .unwrap();
                    assert_eq!(invocation.method_name, "connectUser");
                }

                if expected != "connectUser" {
                    InvocationBuilder::new()
                        .build_response(Some("callback-session"), false, None, None)
                        .unwrap()
                        .send(&mut connection)
                        .unwrap();
                }
            }

            // Withhold connectUser's response. The client must close the
            // uncertain primary stream rather than send another RPC on it.
            assert!(
                matches!(connection.receive_record(), Err(ConnectionError::Closed)),
                "ambiguous startup must close the primary socket without another request"
            );
        });

        let secondary_server = thread::spawn(move || {
            let (mut control, _) = secondary_listener.accept().unwrap();
            assert_eq!(read_action(&mut control), (2, "startup-listener".to_owned()));
            let mut byte = [0u8; 1];
            assert_eq!(control.read(&mut byte).unwrap(), 0);
        });

        let primary = RemotingConnection::connect(
            primary_address,
            Duration::from_secs(2),
            Duration::from_millis(100),
            limits(),
        )
        .unwrap();
        let mut session = MageServerRpcSession::new(primary, "transport-session");
        let version = ClientMageVersion::new(1, 4, 64, "client-build", "V1");
        let user_data = MageUserData::default();
        let config = CallbackTransportConfig::new(
            secondary_address,
            "startup-listener",
            "127.0.0.1",
            45678,
            "callback-session",
        )
        .with_timeouts(Duration::from_secs(2), Duration::from_secs(2));

        let error = match session.login_user_with_callback_transport(
            config,
            UserLoginRequest {
                username: "guest",
                password: "password",
                player_session_id: "callback-session",
                restore_session_id: None,
                version: &version,
                user_id_str: None,
                user_data: &user_data,
            },
        ) {
            Err(error) => error,
            Ok(_) => panic!("withheld connectUser response must time out"),
        };

        assert!(!error.can_continue_primary_rpc());
        assert!(matches!(
            error.failure,
            UserSessionStartFailure::Login(_)
        ));
        assert!(error.to_string().contains("response stream may be desynchronized"));

        primary_server.join().unwrap();
        secondary_server.join().unwrap();
    }

    #[test]
    fn callback_registration_wrapper_preserves_primary_stream_safety() {
        let synchronized = RpcError::CallbackRegistrationIncomplete {
            operation: "open callback stream",
            failure: Box::new(RpcError::SessionIdMismatch {
                expected: "expected".to_owned(),
                actual: Some("actual".to_owned()),
            }),
        };
        assert!(!synchronized.has_ambiguous_primary_exchange());

        let ambiguous = RpcError::CallbackRegistrationIncomplete {
            operation: "open callback stream",
            failure: Box::new(RpcError::Connection(ConnectionError::Closed)),
        };
        assert!(ambiguous.has_ambiguous_primary_exchange());
    }

    #[test]
    fn exception_message_truncation_never_splits_a_utf8_character() {
        let mut message = format!("{}é", "a".repeat(511));
        assert_eq!(message.len(), 513);

        truncate_utf8(&mut message, 512);

        assert_eq!(message, "a".repeat(511));
        assert!(message.is_char_boundary(message.len()));
        assert!(message.len() <= 512);
    }

    #[test]
    fn decodes_uuid_result_from_mageserver_response() {
        let expected = 0x1234_5678_9abc_def0_0fed_cba9_8765_4321_u128;
        let mut builder = InvocationBuilder::new();
        let uuid = builder.add_uuid(expected).unwrap();
        let response = builder
            .build_response(Some("uuid-result-session"), false, Some(uuid), None)
            .unwrap();
        let envelope =
            xmage_jboss_remoting::decode_invocation_response(&response.graph, response.root)
                .unwrap();
        let response = RpcResponse {
            graph: response.graph,
            envelope,
        };

        assert_eq!(response.result_uuid(), Some(expected));
    }

    #[test]
    fn close_shuts_down_read_half_when_closing_marker_write_fails() {
        const STREAM_HEADER: [u8; 4] = [0xac, 0xed, 0x00, 0x05];

        let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let address = listener.local_addr().unwrap();
        let (release_probe, probe_released) = std::sync::mpsc::channel();
        let server = thread::spawn(move || {
            let (mut stream, _) = listener.accept().unwrap();
            let mut header = [0u8; 4];
            stream.read_exact(&mut header).unwrap();
            assert_eq!(header, STREAM_HEADER);
            stream.write_all(&STREAM_HEADER).unwrap();
            stream.flush().unwrap();

            // The client first shuts down only its write half. Wait until
            // close() has attempted the marker write and shut down both halves
            // before sending probe data on the server write half.
            let mut byte = [0u8; 1];
            assert_eq!(stream.read(&mut byte).unwrap(), 0);
            probe_released.recv().unwrap();
            let _ = stream.write_all(b"probe");
        });

        let stream = TcpStream::connect(address).unwrap();
        let mut observer = stream.try_clone().unwrap();
        let connection =
            RemotingConnection::handshake(stream, Duration::from_secs(2), limits()).unwrap();
        let mut session = MageServerRpcSession::new(connection, "close-session");

        observer.shutdown(Shutdown::Write).unwrap();
        assert!(session.close().is_err());
        release_probe.send(()).unwrap();

        let mut probe = [0u8; 1];
        match observer.read(&mut probe) {
            Ok(0) => {}
            Err(error)
                if matches!(
                    error.kind(),
                    std::io::ErrorKind::ConnectionReset
                        | std::io::ErrorKind::ConnectionAborted
                ) => {}
            Ok(count) => panic!(
                "close() left the read half open and delivered {count} probe byte(s)"
            ),
            Err(error) => panic!(
                "close() should shut down the read half, got unexpected error: {error}"
            ),
        }
        server.join().unwrap();
    }

    #[test]
    fn calls_mageserver_over_persistent_remoting_connection() {
        let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let address = listener.local_addr().unwrap();

        let server = thread::spawn(move || {
            let (stream, _) = listener.accept().unwrap();
            let mut connection =
                RemotingConnection::handshake(stream, Duration::from_secs(2), limits()).unwrap();

            let request = connection.receive_record().unwrap();
            let RemotingRecord::Message {
                payload, decoded, ..
            } = request
            else {
                panic!("expected MageServer InvocationRequest");
            };
            let request =
                xmage_jboss_remoting::decode_invocation_request(&decoded.graph, payload).unwrap();
            assert_eq!(request.session_id.as_deref(), Some("rpc-test-session"));
            assert_eq!(
                request.subsystem.as_deref(),
                Some("MAGE.INTERFACES.MAGESERVER")
            );

            let mut builder = InvocationBuilder::new();
            let result = builder.add_string("pong").unwrap();
            let response = builder
                .build_response(Some("rpc-test-session"), false, Some(result), None)
                .unwrap();
            response.send(&mut connection).unwrap();
        });

        let connection = RemotingConnection::connect(
            address,
            Duration::from_secs(2),
            Duration::from_secs(2),
            limits(),
        )
        .unwrap();
        let mut session = MageServerRpcSession::new(connection, "rpc-test-session");

        let response = session
            .call(
                "ping",
                &[
                    RpcArgument::String("player".into()),
                    RpcArgument::String("session".into()),
                ],
            )
            .unwrap();

        assert!(!response.is_exception());
        assert_eq!(response.result_string().as_deref(), Some("pong"));

        server.join().unwrap();
    }

    #[test]
    fn sends_user_preferences_using_the_typed_connect_set_user_data_call() {
        let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let address = listener.local_addr().unwrap();

        let server = thread::spawn(move || {
            let (stream, _) = listener.accept().unwrap();
            let mut connection =
                RemotingConnection::handshake(stream, Duration::from_secs(2), limits()).unwrap();
            let record = connection.receive_record().unwrap();
            let RemotingRecord::Message {
                payload, decoded, ..
            } = record
            else {
                panic!("expected connectSetUserData InvocationRequest");
            };
            let request =
                xmage_jboss_remoting::decode_invocation_request(&decoded.graph, payload).unwrap();
            assert_eq!(request.session_id.as_deref(), Some("transport-session"));
            let invocation = xmage_jboss_remoting::decode_name_based_invocation(
                &decoded.graph,
                request.argument.unwrap(),
            )
            .unwrap();
            assert_eq!(invocation.method_name, "connectSetUserData");
            assert_eq!(invocation.parameters.len(), 4);
            assert_eq!(
                invocation.signature,
                [
                    "java.lang.String",
                    "mage.players.net.UserData",
                    "java.lang.String",
                    "java.lang.String",
                ]
            );
            assert!(matches!(
                decoded.graph.node(invocation.parameters[0].unwrap()),
                Some(ValueNode::String(value))
                    if value.try_to_string().as_deref() == Some("player-session")
            ));
            assert!(matches!(
                decoded.graph.node(invocation.parameters[2].unwrap()),
                Some(ValueNode::String(value))
                    if value.try_to_string().as_deref() == Some("1.4.64-V1")
            ));

            let mut response_builder = InvocationBuilder::new();
            let result = response_builder.add_boolean(true).unwrap();
            response_builder
                .build_response(Some("transport-session"), false, Some(result), None)
                .unwrap()
                .send(&mut connection)
                .unwrap();
        });

        let connection = RemotingConnection::connect(
            address,
            Duration::from_secs(2),
            Duration::from_secs(2),
            limits(),
        )
        .unwrap();
        let mut session = MageServerRpcSession::new(connection, "transport-session");
        let preferences = MageUserData::default();
        let response = session
            .connect_set_user_data(
                "player-session",
                &preferences,
                "1.4.64-V1",
                Some("device-id"),
            )
            .unwrap();
        assert!(!response.is_exception());
        assert_eq!(response.result_boolean(), Some(true));
        server.join().unwrap();
    }

    fn server_state_fixture(session_id: &str) -> RpcResponse {
        use xmage_java_ser::{ClassData, ClassDescriptor, ClassField, GraphBuilder, JavaString};

        fn define_class(
            builder: &mut GraphBuilder,
            name: &str,
            fields: Vec<ClassField>,
            flags: u8,
        ) -> xmage_java_ser::ClassId {
            let class_id = builder.reserve_class().unwrap();
            builder
                .define_class(
                    class_id,
                    ClassDescriptor {
                        name: name.to_owned(),
                        serial_version_uid: 0,
                        flags,
                        fields,
                        proxy_interfaces: vec![],
                        annotations: vec![],
                        superclass: None,
                    },
                )
                .unwrap();
            class_id
        }

        let mut builder = GraphBuilder::new();
        let version_class = define_class(
            &mut builder,
            "mage.utils.MageVersion",
            vec![
                ClassField {
                    name: "major".into(),
                    type_code: b'I',
                    signature: None,
                },
                ClassField {
                    name: "minor".into(),
                    type_code: b'I',
                    signature: None,
                },
                ClassField {
                    name: "release".into(),
                    type_code: b'I',
                    signature: None,
                },
                ClassField {
                    name: "buildTime".into(),
                    type_code: b'L',
                    signature: Some("Ljava/lang/String;".into()),
                },
                ClassField {
                    name: "releaseInfo".into(),
                    type_code: b'L',
                    signature: Some("Ljava/lang/String;".into()),
                },
            ],
            0x02,
        );
        let invocation_response_class = define_class(
            &mut builder,
            "org.jboss.remoting.InvocationResponse",
            vec![
                ClassField {
                    name: "isException".into(),
                    type_code: b'Z',
                    signature: None,
                },
                ClassField {
                    name: "payload".into(),
                    type_code: b'L',
                    signature: Some("Ljava/lang/Object;".into()),
                },
                ClassField {
                    name: "result".into(),
                    type_code: b'L',
                    signature: Some("Ljava/lang/Object;".into()),
                },
                ClassField {
                    name: "sessionId".into(),
                    type_code: b'L',
                    signature: Some("Ljava/lang/String;".into()),
                },
            ],
            0x02,
        );
        let server_state_class = define_class(
            &mut builder,
            "mage.interfaces.ServerState",
            vec![
                ClassField {
                    name: "cardsContentVersion".into(),
                    type_code: b'J',
                    signature: None,
                },
                ClassField {
                    name: "expansionsContentVersion".into(),
                    type_code: b'J',
                    signature: None,
                },
                ClassField {
                    name: "testMode".into(),
                    type_code: b'Z',
                    signature: None,
                },
                ClassField {
                    name: "deckTypes".into(),
                    type_code: b'[',
                    signature: Some("[Ljava/lang/String;".into()),
                },
                ClassField {
                    name: "draftCubes".into(),
                    type_code: b'[',
                    signature: Some("[Ljava/lang/String;".into()),
                },
                ClassField {
                    name: "gameTypes".into(),
                    type_code: b'L',
                    signature: Some("Ljava/util/List;".into()),
                },
                ClassField {
                    name: "playerTypes".into(),
                    type_code: b'[',
                    signature: Some("[Lmage/players/PlayerType;".into()),
                },
                ClassField {
                    name: "tournamentTypes".into(),
                    type_code: b'L',
                    signature: Some("Ljava/util/List;".into()),
                },
                ClassField {
                    name: "version".into(),
                    type_code: b'L',
                    signature: Some("Lmage/utils/MageVersion;".into()),
                },
            ],
            0x02,
        );
        let string_array_class = define_class(&mut builder, "[Ljava.lang.String;", vec![], 0x02);
        let list_class = define_class(
            &mut builder,
            "java.util.ArrayList",
            vec![ClassField {
                name: "size".into(),
                type_code: b'I',
                signature: None,
            }],
            0x03,
        );
        let game_type_class = define_class(
            &mut builder,
            "mage.view.GameTypeView",
            vec![
                ClassField {
                    name: "maxPlayers".into(),
                    type_code: b'I',
                    signature: None,
                },
                ClassField {
                    name: "minPlayers".into(),
                    type_code: b'I',
                    signature: None,
                },
                ClassField {
                    name: "numTeams".into(),
                    type_code: b'I',
                    signature: None,
                },
                ClassField {
                    name: "playersPerTeam".into(),
                    type_code: b'I',
                    signature: None,
                },
                ClassField {
                    name: "useAttackOption".into(),
                    type_code: b'Z',
                    signature: None,
                },
                ClassField {
                    name: "useRange".into(),
                    type_code: b'Z',
                    signature: None,
                },
                ClassField {
                    name: "name".into(),
                    type_code: b'L',
                    signature: Some("Ljava/lang/String;".into()),
                },
            ],
            0x02,
        );
        let tournament_type_class = define_class(
            &mut builder,
            "mage.view.TournamentTypeView",
            vec![
                ClassField {
                    name: "cubeBooster".into(),
                    type_code: b'Z',
                    signature: None,
                },
                ClassField {
                    name: "draft".into(),
                    type_code: b'Z',
                    signature: None,
                },
                ClassField {
                    name: "elimination".into(),
                    type_code: b'Z',
                    signature: None,
                },
                ClassField {
                    name: "jumpstart".into(),
                    type_code: b'Z',
                    signature: None,
                },
                ClassField {
                    name: "limited".into(),
                    type_code: b'Z',
                    signature: None,
                },
                ClassField {
                    name: "maxPlayers".into(),
                    type_code: b'I',
                    signature: None,
                },
                ClassField {
                    name: "minPlayers".into(),
                    type_code: b'I',
                    signature: None,
                },
                ClassField {
                    name: "numBoosters".into(),
                    type_code: b'I',
                    signature: None,
                },
                ClassField {
                    name: "random".into(),
                    type_code: b'Z',
                    signature: None,
                },
                ClassField {
                    name: "reshuffled".into(),
                    type_code: b'Z',
                    signature: None,
                },
                ClassField {
                    name: "richMan".into(),
                    type_code: b'Z',
                    signature: None,
                },
                ClassField {
                    name: "name".into(),
                    type_code: b'L',
                    signature: Some("Ljava/lang/String;".into()),
                },
            ],
            0x02,
        );
        let player_type_class = define_class(&mut builder, "mage.players.PlayerType", vec![], 0x12);
        let player_type_array_class =
            define_class(&mut builder, "[Lmage.players.PlayerType;", vec![], 0x02);

        let game_name = builder.reserve_node().unwrap();
        builder
            .define_node(
                game_name,
                ValueNode::String(JavaString::from("Constructed")),
            )
            .unwrap();
        let game_type_node = builder.reserve_node().unwrap();
        builder
            .define_node(
                game_type_node,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: game_type_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Int(4)),
                            FieldValue::Primitive(PrimitiveValue::Int(2)),
                            FieldValue::Primitive(PrimitiveValue::Int(2)),
                            FieldValue::Primitive(PrimitiveValue::Int(2)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(false)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(true)),
                            FieldValue::Reference(Some(game_name)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();
        let game_types_node = builder.reserve_node().unwrap();
        builder
            .define_node(
                game_types_node,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: list_class,
                        fields: vec![FieldValue::Primitive(PrimitiveValue::Int(1))],
                        custom_data: vec![
                            CustomData::Block(vec![0, 0, 0, 1]),
                            CustomData::Value(game_type_node),
                        ],
                    }],
                },
            )
            .unwrap();

        let human_type = builder.reserve_node().unwrap();
        builder
            .define_node(
                human_type,
                ValueNode::Enum {
                    class: player_type_class,
                    constant: JavaString::from("HUMAN"),
                },
            )
            .unwrap();
        let bot_type = builder.reserve_node().unwrap();
        builder
            .define_node(
                bot_type,
                ValueNode::Enum {
                    class: player_type_class,
                    constant: JavaString::from("COMPUTER_DRAFT_BOT"),
                },
            )
            .unwrap();
        let player_types_node = builder.reserve_node().unwrap();
        builder
            .define_node(
                player_types_node,
                ValueNode::Array {
                    class: player_type_array_class,
                    elements: ArrayElements::References(vec![Some(human_type), Some(bot_type)]),
                },
            )
            .unwrap();

        let tournament_name = builder.reserve_node().unwrap();
        builder
            .define_node(
                tournament_name,
                ValueNode::String(JavaString::from("Pauper")),
            )
            .unwrap();
        let tournament_type_node = builder.reserve_node().unwrap();
        builder
            .define_node(
                tournament_type_node,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: tournament_type_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Boolean(false)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(false)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(true)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(false)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(true)),
                            FieldValue::Primitive(PrimitiveValue::Int(8)),
                            FieldValue::Primitive(PrimitiveValue::Int(4)),
                            FieldValue::Primitive(PrimitiveValue::Int(3)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(false)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(false)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(false)),
                            FieldValue::Reference(Some(tournament_name)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();
        let tournament_types_node = builder.reserve_node().unwrap();
        builder
            .define_node(
                tournament_types_node,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: list_class,
                        fields: vec![FieldValue::Primitive(PrimitiveValue::Int(1))],
                        custom_data: vec![
                            CustomData::Block(vec![0, 0, 0, 1]),
                            CustomData::Value(tournament_type_node),
                        ],
                    }],
                },
            )
            .unwrap();

        let deck_type = builder.reserve_node().unwrap();
        builder
            .define_node(deck_type, ValueNode::String(JavaString::from("Standard")))
            .unwrap();
        let deck_array = builder.reserve_node().unwrap();
        builder
            .define_node(
                deck_array,
                ValueNode::Array {
                    class: string_array_class,
                    elements: ArrayElements::References(vec![Some(deck_type)]),
                },
            )
            .unwrap();

        let cube = builder.reserve_node().unwrap();
        builder
            .define_node(cube, ValueNode::String(JavaString::from("Vintage Cube")))
            .unwrap();
        let cube_array = builder.reserve_node().unwrap();
        builder
            .define_node(
                cube_array,
                ValueNode::Array {
                    class: string_array_class,
                    elements: ArrayElements::References(vec![Some(cube)]),
                },
            )
            .unwrap();

        let build_time = builder.reserve_node().unwrap();
        builder
            .define_node(
                build_time,
                ValueNode::String(JavaString::from("server-build")),
            )
            .unwrap();
        let release_info = builder.reserve_node().unwrap();
        builder
            .define_node(release_info, ValueNode::String(JavaString::from("V1")))
            .unwrap();

        let version_node = builder.reserve_node().unwrap();
        builder
            .define_node(
                version_node,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: version_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Int(1)),
                            FieldValue::Primitive(PrimitiveValue::Int(4)),
                            FieldValue::Primitive(PrimitiveValue::Int(64)),
                            FieldValue::Reference(Some(build_time)),
                            FieldValue::Reference(Some(release_info)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let server_state_node = builder.reserve_node().unwrap();
        builder
            .define_node(
                server_state_node,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: server_state_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Long(111)),
                            FieldValue::Primitive(PrimitiveValue::Long(222)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(true)),
                            FieldValue::Reference(Some(deck_array)),
                            FieldValue::Reference(Some(cube_array)),
                            FieldValue::Reference(Some(game_types_node)),
                            FieldValue::Reference(Some(player_types_node)),
                            FieldValue::Reference(Some(tournament_types_node)),
                            FieldValue::Reference(Some(version_node)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();
        let response_session = builder.reserve_node().unwrap();
        builder
            .define_node(
                response_session,
                ValueNode::String(JavaString::from(session_id)),
            )
            .unwrap();
        let invocation_response_node = builder.reserve_node().unwrap();
        builder
            .define_node(
                invocation_response_node,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: invocation_response_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Boolean(false)),
                            FieldValue::Reference(None),
                            FieldValue::Reference(Some(server_state_node)),
                            FieldValue::Reference(Some(response_session)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();
        builder.add_root(invocation_response_node).unwrap();

        RpcResponse {
            graph: builder.finish().unwrap(),
            envelope: InvocationResponseView {
                session_id: Some("transport-session".into()),
                is_exception: false,
                result: Some(server_state_node),
                payload: None,
            },
        }
    }

    #[test]
    fn formats_the_client_version_like_the_pinned_mage_version() {
        let with_build = ClientMageVersion::new(1, 4, 64, "2026-12-27", "V1");
        assert_eq!(
            with_build.user_data_version_string(),
            "1.4.64-V1 (build: 2026-12-27)"
        );

        let without_build = ClientMageVersion::new(1, 4, 64, "", "V1");
        assert_eq!(without_build.user_data_version_string(), "1.4.64-V1");
    }

    #[test]
    fn decodes_server_state_fields_and_version_compatibility() {
        let response = server_state_fixture("transport-session");
        let state = response.server_state().unwrap();
        assert_eq!(state.cards_content_version, 111);
        assert_eq!(state.expansions_content_version, 222);
        assert!(state.test_mode);
        assert_eq!(state.deck_types, ["Standard"]);
        assert_eq!(state.draft_cubes, ["Vintage Cube"]);
        assert!(state.game_types.is_some());
        let game = &state.game_type_options.as_ref().unwrap()[0];
        assert_eq!(game.name, "Constructed");
        assert_eq!((game.min_players, game.max_players), (2, 4));
        assert_eq!((game.num_teams, game.players_per_team), (2, 2));
        assert!(!game.use_attack_option);
        assert!(game.use_range);
        assert_eq!(
            state.player_type_names.as_deref(),
            Some(["HUMAN".to_owned(), "COMPUTER_DRAFT_BOT".to_owned()].as_slice())
        );
        let tournament = &state.tournament_type_options.as_ref().unwrap()[0];
        assert_eq!(tournament.name, "Pauper");
        assert!(tournament.elimination);
        assert!(tournament.limited);
        assert_eq!((tournament.min_players, tournament.max_players), (4, 8));
        assert_eq!(tournament.num_boosters, 3);
        assert_eq!(state.version.major, 1);
        assert_eq!(state.version.minor, 4);
        assert_eq!(state.version.release, 64);
        assert_eq!(state.version.release_info, "V1");
        assert_eq!(state.version.build_time, "server-build");

        let client = ClientMageVersion::new(1, 4, 64, "client-build", "V1");
        assert!(client.is_compatible_with(&state.version));
        assert!(!client.is_compatible_with(&ClientMageVersion::new(
            1,
            4,
            64,
            "different-build",
            "V1-beta1"
        )));
        assert!(!client.is_compatible_with(&ClientMageVersion::new(
            1,
            4,
            65,
            "same-qualifier",
            "V1"
        )));
    }

    #[test]
    fn calls_connect_user_with_distinct_player_session_and_transport_session() {
        let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let address = listener.local_addr().unwrap();

        let server = thread::spawn(move || {
            let (stream, _) = listener.accept().unwrap();
            let mut connection =
                RemotingConnection::handshake(stream, Duration::from_secs(2), limits()).unwrap();
            let request = connection.receive_record().unwrap();
            let RemotingRecord::Message {
                payload, decoded, ..
            } = request
            else {
                panic!("expected connectUser InvocationRequest");
            };
            let request =
                xmage_jboss_remoting::decode_invocation_request(&decoded.graph, payload).unwrap();
            assert_eq!(request.session_id.as_deref(), Some("transport-session"));
            assert_eq!(
                request.subsystem.as_deref(),
                Some("MAGE.INTERFACES.MAGESERVER")
            );
            let invocation = xmage_jboss_remoting::decode_name_based_invocation(
                &decoded.graph,
                request.argument.unwrap(),
            )
            .unwrap();
            assert_eq!(invocation.method_name, "connectUser");
            assert_eq!(
                invocation.signature,
                [
                    "java.lang.String",
                    "java.lang.String",
                    "java.lang.String",
                    "java.lang.String",
                    "mage.utils.MageVersion",
                    "java.lang.String",
                ]
            );
            assert_eq!(invocation.parameters.len(), 6);

            let player_session = invocation.parameters[2].unwrap();
            assert!(matches!(
                decoded.graph.node(player_session),
                Some(ValueNode::String(value))
                    if value.try_to_string().as_deref() == Some("player-session")
            ));
            let restore_session = invocation.parameters[3].unwrap();
            assert!(matches!(
                decoded.graph.node(restore_session),
                Some(ValueNode::String(value))
                    if value.try_to_string().as_deref() == Some("restore-session")
            ));
            let version_node = invocation.parameters[4].unwrap();
            let Some(ValueNode::Object { class_data }) = decoded.graph.node(version_node) else {
                panic!("connectUser MageVersion should be a Java DTO");
            };
            let version_class = decoded
                .graph
                .class(class_data.last().unwrap().class)
                .unwrap();
            assert_eq!(version_class.name, "mage.utils.MageVersion");
            assert_eq!(
                version_class
                    .fields
                    .iter()
                    .map(|field| field.name.as_str())
                    .collect::<Vec<_>>(),
                ["major", "minor", "release", "buildTime", "releaseInfo"]
            );

            let mut response_builder = InvocationBuilder::new();
            let result = response_builder.add_boolean(true).unwrap();
            let response = response_builder
                .build_response(Some("transport-session"), false, Some(result), None)
                .unwrap();
            response.send(&mut connection).unwrap();
        });

        let connection = RemotingConnection::connect(
            address,
            Duration::from_secs(2),
            Duration::from_secs(2),
            limits(),
        )
        .unwrap();
        let mut session = MageServerRpcSession::new(connection, "transport-session");
        let version = ClientMageVersion::new(1, 4, 64, "2026-12-27", "1.4.64-V1");
        let response = session
            .connect_user(
                "guest",
                "password",
                "player-session",
                Some("restore-session"),
                &version,
                Some("local-user-id"),
            )
            .unwrap();
        assert!(!response.is_exception());
        assert_eq!(response.result_boolean(), Some(true));

        server.join().unwrap();
    }

    #[test]
    fn login_user_completes_connect_server_state_and_preferences_in_order() {
        let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let address = listener.local_addr().unwrap();

        let server = thread::spawn(move || {
            let (stream, _) = listener.accept().unwrap();
            let mut connection =
                RemotingConnection::handshake(stream, Duration::from_secs(2), limits()).unwrap();

            for expected in ["connectUser", "getServerState", "connectSetUserData"] {
                let record = connection.receive_record().unwrap();
                let RemotingRecord::Message {
                    payload, decoded, ..
                } = record
                else {
                    panic!("expected {expected} InvocationRequest");
                };
                let request =
                    xmage_jboss_remoting::decode_invocation_request(&decoded.graph, payload)
                        .unwrap();
                assert_eq!(request.session_id.as_deref(), Some("transport-session"));
                let invocation = xmage_jboss_remoting::decode_name_based_invocation(
                    &decoded.graph,
                    request.argument.expect("RPC argument"),
                )
                .unwrap();
                assert_eq!(invocation.method_name, expected);

                if expected == "connectSetUserData" {
                    assert_eq!(invocation.parameters.len(), 4);
                    assert!(matches!(
                        decoded.graph.node(invocation.parameters[2].unwrap()),
                        Some(ValueNode::String(value))
                            if value.try_to_string().as_deref()
                                == Some("1.4.64-V1 (build: client-build)")
                    ));
                }

                if expected == "getServerState" {
                    let state = server_state_fixture("transport-session");
                    let root = *state
                        .graph
                        .roots()
                        .first()
                        .expect("InvocationResponse root");
                    let serialized = xmage_java_ser::encode_stream(
                        &state.graph,
                        &[
                            xmage_java_ser::StreamItem::BlockData(vec![22]),
                            xmage_java_ser::StreamItem::Reset,
                            xmage_java_ser::StreamItem::Object(root),
                        ],
                        limits(),
                    )
                    .unwrap();
                    connection.send_serialized_stream(&serialized).unwrap();
                } else {
                    let mut response_builder = InvocationBuilder::new();
                    let result = response_builder.add_boolean(true).unwrap();
                    response_builder
                        .build_response(Some("transport-session"), false, Some(result), None)
                        .unwrap()
                        .send(&mut connection)
                        .unwrap();
                }
            }
        });

        let connection = RemotingConnection::connect(
            address,
            Duration::from_secs(2),
            Duration::from_secs(2),
            limits(),
        )
        .unwrap();
        let mut session = MageServerRpcSession::new(connection, "transport-session");
        let version = ClientMageVersion::new(1, 4, 64, "client-build", "V1");
        let preferences = MageUserData::default();
        let result = session
            .login_user(UserLoginRequest {
                username: "guest",
                password: "password",
                player_session_id: "player-session",
                restore_session_id: Some("restore-session"),
                version: &version,
                user_id_str: Some("device-id"),
                user_data: &preferences,
            })
            .unwrap();

        assert_eq!(result.connect_user_response.result_boolean(), Some(true));
        assert_eq!(result.server_state.version.release, 64);
        assert_eq!(
            result.server_state.game_type_options.as_ref().unwrap()[0].name,
            "Constructed"
        );
        assert_eq!(
            result.server_state.player_type_names.as_deref(),
            Some(["HUMAN".to_owned(), "COMPUTER_DRAFT_BOT".to_owned()].as_slice())
        );
        assert_eq!(result.user_data_accepted, Some(true));

        server.join().unwrap();
    }

    #[test]
    fn login_user_stops_after_connect_user_rejects_the_login() {
        let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let address = listener.local_addr().unwrap();

        let server = thread::spawn(move || {
            let (stream, _) = listener.accept().unwrap();
            let mut connection =
                RemotingConnection::handshake(stream, Duration::from_secs(2), limits()).unwrap();
            let request = connection.receive_record().unwrap();
            let RemotingRecord::Message {
                payload, decoded, ..
            } = request
            else {
                panic!("expected connectUser InvocationRequest");
            };
            let request =
                xmage_jboss_remoting::decode_invocation_request(&decoded.graph, payload).unwrap();
            let invocation = xmage_jboss_remoting::decode_name_based_invocation(
                &decoded.graph,
                request.argument.unwrap(),
            )
            .unwrap();
            assert_eq!(invocation.method_name, "connectUser");

            let mut response_builder = InvocationBuilder::new();
            let result = response_builder.add_boolean(false).unwrap();
            response_builder
                .build_response(Some("transport-session"), false, Some(result), None)
                .unwrap()
                .send(&mut connection)
                .unwrap();
        });

        let connection = RemotingConnection::connect(
            address,
            Duration::from_secs(2),
            Duration::from_secs(2),
            limits(),
        )
        .unwrap();
        let mut session = MageServerRpcSession::new(connection, "transport-session");
        let version = ClientMageVersion::new(1, 4, 64, "client-build", "V1");
        let user_data = MageUserData::default();
        let error = session
            .login_user(UserLoginRequest {
                username: "guest",
                password: "bad-password",
                player_session_id: "player-session",
                restore_session_id: None,
                version: &version,
                user_id_str: None,
                user_data: &user_data,
            })
            .unwrap_err();
        assert!(matches!(error, RpcError::AuthenticationRejected));
        server.join().unwrap();
    }

    #[test]
    fn discovers_secondary_locator_with_sessionless_internal_invocation() {
        let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let address = listener.local_addr().unwrap();

        let server = thread::spawn(move || {
            let (stream, _) = listener.accept().unwrap();
            let mut connection =
                RemotingConnection::handshake(stream, Duration::from_secs(2), limits()).unwrap();

            let request = connection.receive_record().unwrap();
            let RemotingRecord::Message {
                payload, decoded, ..
            } = request
            else {
                panic!("expected internal InvocationRequest");
            };
            let request =
                xmage_jboss_remoting::decode_invocation_request(&decoded.graph, payload).unwrap();
            assert!(request.session_id.is_none());
            assert!(request.subsystem.is_none());
            let invocation = xmage_jboss_remoting::decode_internal_invocation(
                &decoded.graph,
                request.argument.unwrap(),
            )
            .unwrap();
            assert_eq!(invocation.method_name, "getSecondaryInvokerLocator");
            assert!(invocation.parameters.is_empty());

            let mut builder = InvocationBuilder::new();
            let locator = builder
                .add_invoker_locator(
                    "bisocket",
                    "127.0.0.1",
                    4447,
                    "/",
                    &[("serverBindAddress".into(), "127.0.0.1".into())],
                )
                .unwrap();
            let response = builder
                .build_response(None, false, Some(locator), None)
                .unwrap();
            response.send(&mut connection).unwrap();
        });

        let connection = RemotingConnection::connect(
            address,
            Duration::from_secs(2),
            Duration::from_secs(2),
            limits(),
        )
        .unwrap();
        let mut session = MageServerRpcSession::new(connection, "transporter-session");
        let (_response, locator) = session.discover_secondary_locator().unwrap();

        assert_eq!(locator.protocol.as_deref(), Some("bisocket"));
        assert_eq!(locator.host.as_deref(), Some("127.0.0.1"));
        assert_eq!(locator.port, 4447);
        assert_eq!(locator.path.as_deref(), Some(""));

        server.join().unwrap();
    }

    #[test]
    fn establishes_callback_lease_with_direct_ping_string_and_lease_session() {
        let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let address = listener.local_addr().unwrap();

        let server = thread::spawn(move || {
            let (stream, _) = listener.accept().unwrap();
            let mut connection =
                RemotingConnection::handshake(stream, Duration::from_secs(2), limits()).unwrap();

            let request = connection.receive_record().unwrap();
            let RemotingRecord::Message {
                payload, decoded, ..
            } = request
            else {
                panic!("expected lease ping InvocationRequest");
            };
            let request =
                xmage_jboss_remoting::decode_invocation_request(&decoded.graph, payload).unwrap();
            assert_eq!(
                request.session_id.as_deref(),
                Some("callback-lease-session")
            );
            assert!(request.subsystem.is_none());
            let Some(ValueNode::String(argument)) = decoded.graph.node(request.argument.unwrap())
            else {
                panic!("lease ping arg should be a direct Java String");
            };
            assert_eq!(argument.try_to_string().as_deref(), Some("$PING$"));

            let response = InvocationBuilder::new()
                .build_response(Some("callback-lease-session"), false, None, None)
                .unwrap();
            response.send(&mut connection).unwrap();
        });

        let connection = RemotingConnection::connect(
            address,
            Duration::from_secs(2),
            Duration::from_secs(2),
            limits(),
        )
        .unwrap();
        let mut session = MageServerRpcSession::new(connection, "transporter-session");
        let response = session
            .establish_callback_lease("callback-lease-session", "lease-pinger-1", 123456789)
            .unwrap();

        assert!(!response.is_exception());
        server.join().unwrap();
    }

    #[test]
    fn disconnects_callback_holder_before_releasing_invoker_lease() {
        let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let address = listener.local_addr().unwrap();

        let server = thread::spawn(move || {
            let (stream, _) = listener.accept().unwrap();
            let mut connection =
                RemotingConnection::handshake(stream, Duration::from_secs(2), limits()).unwrap();

            for expected_index in 0..2 {
                let request = connection.receive_record().unwrap();
                let RemotingRecord::Message {
                    payload, decoded, ..
                } = request
                else {
                    panic!("expected lease disconnect InvocationRequest");
                };
                let request =
                    xmage_jboss_remoting::decode_invocation_request(&decoded.graph, payload)
                        .unwrap();
                assert_eq!(request.session_id.as_deref(), Some("lease-session"));
                assert!(request.return_payload.is_none());
                assert!(matches!(
                    decoded.graph.node(request.argument.unwrap()),
                    Some(ValueNode::String(value))
                        if value.try_to_string().as_deref() == Some("$DISCONNECT$")
                ));
                let Some(ValueNode::Object { class_data }) =
                    decoded.graph.node(request.request_payload.unwrap())
                else {
                    panic!("disconnect requestPayload should be a HashMap");
                };
                let custom_data = &class_data.last().unwrap().custom_data;
                if expected_index == 0 {
                    assert_eq!(custom_data.len(), 5);
                    let holder_nodes: Vec<_> = custom_data
                        .iter()
                        .filter_map(|item| match item {
                            CustomData::Value(node) => Some(*node),
                            _ => None,
                        })
                        .collect();
                    assert!(holder_nodes.iter().any(|node| matches!(
                        decoded.graph.node(*node),
                        Some(ValueNode::Object { class_data })
                            if decoded.graph.class(class_data.last().unwrap().class)
                                .is_some_and(|class| class.name == "org.jboss.remoting.ClientHolder")
                    )));
                } else {
                    assert_eq!(custom_data.len(), 3);
                }

                let response = InvocationBuilder::new()
                    .build_response(Some("lease-session"), false, None, None)
                    .unwrap();
                response.send(&mut connection).unwrap();
            }
        });

        let connection = RemotingConnection::connect(
            address,
            Duration::from_secs(2),
            Duration::from_secs(2),
            limits(),
        )
        .unwrap();
        let mut session = MageServerRpcSession::new(connection, "transport-session");
        let lease = CallbackLease::new("lease-session", "lease-pinger", "callback-session", 5_000);
        let (holder, disconnected) = session.disconnect_callback_lease(&lease).unwrap();
        assert!(!holder.is_exception());
        assert!(!disconnected.is_exception());

        server.join().unwrap();
    }

    #[test]
    fn renews_callback_lease_with_client_holder_on_lease_session() {
        let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let address = listener.local_addr().unwrap();

        let server = thread::spawn(move || {
            let (stream, _) = listener.accept().unwrap();
            let mut connection =
                RemotingConnection::handshake(stream, Duration::from_secs(2), limits()).unwrap();

            let request = connection.receive_record().unwrap();
            let RemotingRecord::Message {
                payload, decoded, ..
            } = request
            else {
                panic!("expected callback lease renewal InvocationRequest");
            };
            let request =
                xmage_jboss_remoting::decode_invocation_request(&decoded.graph, payload).unwrap();
            assert_eq!(request.session_id.as_deref(), Some("lease-session"));
            assert!(request.subsystem.is_none());
            assert!(request.return_payload.is_none());
            let Some(ValueNode::String(argument)) = decoded
                .graph
                .node(request.argument.expect("lease argument"))
            else {
                panic!("lease renewal argument should be a Java String");
            };
            assert_eq!(argument.try_to_string().as_deref(), Some("$PING$"));
            assert!(request.request_payload.is_some());

            let response = InvocationBuilder::new()
                .build_response(Some("lease-session"), false, None, None)
                .unwrap();
            response.send(&mut connection).unwrap();
        });

        let connection = RemotingConnection::connect(
            address,
            Duration::from_secs(2),
            Duration::from_secs(2),
            limits(),
        )
        .unwrap();
        let mut session = MageServerRpcSession::new(connection, "transport-session");
        let lease = CallbackLease::new("lease-session", "lease-pinger", "callback-session", 5_000);
        assert_eq!(lease.renewal_interval(), Duration::from_secs(5));

        let response = session
            .renew_callback_lease(&lease, 1_735_000_000_123)
            .unwrap();
        assert!(!response.is_exception());

        server.join().unwrap();
    }

    fn nested_lease_period_response(period_ms: i64) -> RpcResponse {
        use xmage_java_ser::{ClassData, ClassDescriptor, ClassField, GraphBuilder, JavaString};

        fn define_class(
            builder: &mut GraphBuilder,
            name: &str,
            fields: Vec<ClassField>,
            flags: u8,
        ) -> xmage_java_ser::ClassId {
            let class_id = builder.reserve_class().unwrap();
            builder
                .define_class(
                    class_id,
                    ClassDescriptor {
                        name: name.to_owned(),
                        serial_version_uid: 0,
                        flags,
                        fields,
                        proxy_interfaces: vec![],
                        annotations: vec![],
                        superclass: None,
                    },
                )
                .unwrap();
            class_id
        }

        let mut builder = GraphBuilder::new();
        let long_class = define_class(
            &mut builder,
            "java.lang.Long",
            vec![ClassField {
                name: "value".into(),
                type_code: b'J',
                signature: None,
            }],
            0x02,
        );
        let map_class = define_class(
            &mut builder,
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
        );
        let response_class = define_class(
            &mut builder,
            "org.jboss.remoting.InvocationResponse",
            vec![
                ClassField {
                    name: "isException".into(),
                    type_code: b'Z',
                    signature: None,
                },
                ClassField {
                    name: "payload".into(),
                    type_code: b'L',
                    signature: Some("Ljava/lang/Object;".into()),
                },
                ClassField {
                    name: "result".into(),
                    type_code: b'L',
                    signature: Some("Ljava/lang/Object;".into()),
                },
                ClassField {
                    name: "sessionId".into(),
                    type_code: b'L',
                    signature: Some("Ljava/lang/String;".into()),
                },
            ],
            0x02,
        );

        let long_node = builder.reserve_node().unwrap();
        builder
            .define_node(
                long_node,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: long_class,
                        fields: vec![FieldValue::Primitive(PrimitiveValue::Long(period_ms))],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let key_node = builder.reserve_node().unwrap();
        builder
            .define_node(
                key_node,
                ValueNode::String(JavaString::from("clientLeasePeriod")),
            )
            .unwrap();

        let map_node = builder.reserve_node().unwrap();
        builder
            .define_node(
                map_node,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: map_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Float(0.75)),
                            FieldValue::Primitive(PrimitiveValue::Int(12)),
                        ],
                        custom_data: vec![
                            CustomData::Block(vec![0, 0, 0, 16, 0, 0, 0, 1]),
                            CustomData::Value(key_node),
                            CustomData::Value(long_node),
                        ],
                    }],
                },
            )
            .unwrap();

        let nested_response = builder.reserve_node().unwrap();
        builder
            .define_node(
                nested_response,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: response_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Boolean(false)),
                            FieldValue::Reference(Some(map_node)),
                            FieldValue::Reference(None),
                            FieldValue::Reference(None),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();
        builder.add_root(nested_response).unwrap();

        RpcResponse {
            graph: builder.finish().unwrap(),
            envelope: InvocationResponseView {
                session_id: Some("lease-session".into()),
                is_exception: false,
                result: Some(nested_response),
                payload: None,
            },
        }
    }

    #[test]
    fn callback_lease_uses_negotiated_period_from_nested_bootstrap_response() {
        let response = nested_lease_period_response(2_500);
        assert_eq!(response.negotiated_lease_period_ms(), Some(2_500));

        let lease = CallbackLease::from_bootstrap_response(
            "lease-session",
            "lease-pinger",
            "callback-session",
            &response,
        );
        assert_eq!(lease.lease_period_ms(), 2_500);
        assert_eq!(lease.renewal_interval(), Duration::from_millis(2_500));

        let fallback = CallbackLease::from_bootstrap_response(
            "lease-session",
            "lease-pinger",
            "callback-session",
            &nested_lease_period_response(0),
        );
        assert_eq!(fallback.lease_period_ms(), DEFAULT_CALLBACK_LEASE_PERIOD_MS);
    }

    #[test]
    fn establishes_and_closes_callback_transport_across_rpc_and_bisocket_sockets() {
        use std::io::{Read, Write};
        use std::sync::mpsc;

        let primary_listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let primary_address = primary_listener.local_addr().unwrap();
        let secondary_listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let secondary_address = secondary_listener.local_addr().unwrap();
        let (registered_tx, registered_rx) = mpsc::channel();

        let primary_server = thread::spawn(move || {
            let (stream, _) = primary_listener.accept().unwrap();
            let mut connection =
                RemotingConnection::handshake(stream, Duration::from_secs(2), limits()).unwrap();

            for expected in [
                "addListener",
                "open-stream",
                "connectUser",
                "getServerState",
                "connectSetUserData",
                "removeListener",
            ] {
                let record = connection.receive_record().unwrap();
                let RemotingRecord::Message {
                    payload, decoded, ..
                } = record
                else {
                    panic!("expected callback registration InvocationRequest");
                };
                let request =
                    xmage_jboss_remoting::decode_invocation_request(&decoded.graph, payload)
                        .unwrap();
                let callback_request =
                    matches!(expected, "addListener" | "open-stream" | "removeListener");
                assert_eq!(
                    request.session_id.as_deref(),
                    Some("callback-session"),
                    "stock SessionImpl uses the callback Client session for every post-setup MageServer request"
                );

                if callback_request {
                    assert_eq!(request.subsystem.as_deref(), Some(CALLBACK_SUBSYSTEM));
                    if expected == "open-stream" {
                        assert!(request.argument.is_none());
                        assert!(request.locator.is_none());
                    } else {
                        let invocation = xmage_jboss_remoting::decode_internal_invocation(
                            &decoded.graph,
                            request.argument.unwrap(),
                        )
                        .unwrap();
                        assert_eq!(invocation.method_name, expected);
                    }
                } else {
                    let argument = request.argument.unwrap();
                    let invocation_name = match xmage_jboss_remoting::decode_name_based_invocation(
                        &decoded.graph,
                        argument,
                    ) {
                        Ok(invocation) => invocation.method_name,
                        Err(_) => {
                            xmage_jboss_remoting::decode_internal_invocation(
                                &decoded.graph,
                                argument,
                            )
                            .unwrap()
                            .method_name
                        }
                    };
                    assert_eq!(
                        invocation_name, expected,
                        "unexpected remoting method while waiting for {expected}"
                    );
                }

                if expected == "getServerState" {
                    let state = server_state_fixture("callback-session");
                    let root = *state
                        .graph
                        .roots()
                        .first()
                        .expect("ServerState response root");
                    let serialized = xmage_java_ser::encode_stream(
                        &state.graph,
                        &[
                            xmage_java_ser::StreamItem::BlockData(vec![22]),
                            xmage_java_ser::StreamItem::Reset,
                            xmage_java_ser::StreamItem::Object(root),
                        ],
                        limits(),
                    )
                    .unwrap();
                    connection.send_serialized_stream(&serialized).unwrap();
                } else {
                    let mut response_builder = InvocationBuilder::new();
                    let result = if matches!(expected, "connectUser" | "connectSetUserData") {
                        Some(response_builder.add_boolean(true).unwrap())
                    } else {
                        None
                    };
                    response_builder
                        .build_response(Some("callback-session"), false, result, None)
                        .unwrap()
                        .send(&mut connection)
                        .unwrap();
                }

                if expected == "open-stream" {
                    registered_tx.send(()).unwrap();
                }
            }
        });

        let secondary_server = thread::spawn(move || {
            let (mut control, _) = secondary_listener.accept().unwrap();
            let mut action_header = [0u8; 3];
            control.read_exact(&mut action_header).unwrap();
            assert_eq!(action_header[0], 2);
            let length = u16::from_be_bytes([action_header[1], action_header[2]]) as usize;
            let mut listener_id = vec![0u8; length];
            control.read_exact(&mut listener_id).unwrap();
            assert_eq!(listener_id, b"listener-integrated");

            registered_rx.recv_timeout(Duration::from_secs(2)).unwrap();
            control.write_all(&[1, 4]).unwrap();
            control.flush().unwrap();

            let (mut callback, _) = secondary_listener.accept().unwrap();
            let mut callback_action_header = [0u8; 3];
            callback.read_exact(&mut callback_action_header).unwrap();
            assert_eq!(callback_action_header[0], 4);
            let callback_id_length =
                u16::from_be_bytes([callback_action_header[1], callback_action_header[2]]) as usize;
            let mut callback_listener_id = vec![0u8; callback_id_length];
            callback.read_exact(&mut callback_listener_id).unwrap();
            assert_eq!(callback_listener_id, b"listener-integrated");

            let mut callback_stream_header = [0u8; 4];
            callback.read_exact(&mut callback_stream_header).unwrap();
            assert_eq!(callback_stream_header, [0xac, 0xed, 0x00, 0x05]);
            callback.write_all(&callback_stream_header).unwrap();
            callback.flush().unwrap();
        });

        let primary = RemotingConnection::connect(
            primary_address,
            Duration::from_secs(2),
            Duration::from_secs(2),
            limits(),
        )
        .unwrap();
        let mut session = MageServerRpcSession::new(primary, "transport-session");

        let version = ClientMageVersion::new(1, 4, 64, "client-build", "V1");
        let preferences = MageUserData::default();

        let mismatched = crate::callback_transport::CallbackTransportConfig::new(
            secondary_address,
            "listener-mismatch",
            "127.0.0.1",
            45678,
            "wrong-callback-session",
        );
        let mismatch = match session.login_user_with_callback_transport(
            mismatched,
            UserLoginRequest {
                username: "guest",
                password: "password",
                player_session_id: "callback-session",
                restore_session_id: None,
                version: &version,
                user_id_str: None,
                user_data: &preferences,
            },
        ) {
            Err(error) => error,
            Ok(_) => panic!("mismatched callback/player session IDs must be rejected"),
        };
        assert!(matches!(
            mismatch.failure,
            UserSessionStartFailure::CallbackSessionIdMismatch
        ));

        let config = crate::callback_transport::CallbackTransportConfig::new(
            secondary_address,
            "listener-integrated",
            "127.0.0.1",
            45678,
            "callback-session",
        )
        .with_timeouts(Duration::from_secs(2), Duration::from_secs(2));
        let mut connected = session
            .login_user_with_callback_transport(
                config,
                UserLoginRequest {
                    username: "guest",
                    password: "password",
                    player_session_id: "callback-session",
                    restore_session_id: Some("restore-session"),
                    version: &version,
                    user_id_str: Some("device-id"),
                    user_data: &preferences,
                },
            )
            .unwrap();
        assert!(
            !connected
                .callback_registration
                .add_listener_response
                .is_exception()
        );
        assert!(
            !connected
                .callback_registration
                .stream_open_response
                .is_exception()
        );
        assert_eq!(
            connected.login.connect_user_response.result_boolean(),
            Some(true)
        );
        assert_eq!(connected.login.server_state.version.release, 64);
        assert_eq!(connected.login.user_data_accepted, Some(true));
        // The control connection is ready, but XMage asks for an action-4
        // socket only when it has a callback to deliver. It must not block
        // callback-first login waiting for this lazy command.
        assert!(!connected.callback_transport.has_callback_socket());
        assert_eq!(
            connected
                .callback_transport
                .receive_control_command()
                .unwrap(),
            crate::jboss_remoting::BisocketCommand::Ping
        );
        assert_eq!(
            connected
                .callback_transport
                .receive_control_command()
                .unwrap(),
            crate::jboss_remoting::BisocketCommand::CreateCallbackSocket
        );
        assert!(connected.callback_transport.has_callback_socket());

        let removed = session
            .close_callback_transport(connected.callback_transport)
            .unwrap();
        assert!(!removed.is_exception());

        primary_server.join().unwrap();
        secondary_server.join().unwrap();
    }

    #[test]
    fn reconnects_primary_rpc_and_reauthenticates_with_a_fresh_callback_session() {
        use std::io::{Read, Write};
        use std::net::TcpStream;
        use std::sync::mpsc;

        let old_primary_listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let old_primary_address = old_primary_listener.local_addr().unwrap();
        let old_primary_server = thread::spawn(move || {
            let (stream, _) = old_primary_listener.accept().unwrap();
            let connection =
                RemotingConnection::handshake(stream, Duration::from_secs(2), limits()).unwrap();
            drop(connection);
        });

        let old_secondary_listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let old_secondary_address = old_secondary_listener.local_addr().unwrap();
        let old_secondary_server = thread::spawn(move || {
            let (mut control, _) = old_secondary_listener.accept().unwrap();
            let mut header = [0u8; 3];
            control.read_exact(&mut header).unwrap();
            assert_eq!(header[0], 2);
            let length = u16::from_be_bytes([header[1], header[2]]) as usize;
            let mut listener_id = vec![0u8; length];
            control.read_exact(&mut listener_id).unwrap();
            assert_eq!(listener_id, b"listener-old");
            let mut byte = [0u8; 1];
            let _ = control.read(&mut byte);
        });

        let new_primary_listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let new_primary_address = new_primary_listener.local_addr().unwrap();
        let new_secondary_listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let new_secondary_address = new_secondary_listener.local_addr().unwrap();
        let (registered_tx, registered_rx) = mpsc::channel();

        let new_primary_server = thread::spawn(move || {
            let (stream, _) = new_primary_listener.accept().unwrap();
            let mut connection =
                RemotingConnection::handshake(stream, Duration::from_secs(2), limits()).unwrap();

            for expected in [
                "addListener",
                "open-stream",
                "connectUser",
                "getServerState",
                "connectSetUserData",
                "removeListener",
            ] {
                let record = connection.receive_record().unwrap();
                let RemotingRecord::Message {
                    payload, decoded, ..
                } = record
                else {
                    panic!("expected {expected} callback-first startup request");
                };
                let request =
                    xmage_jboss_remoting::decode_invocation_request(&decoded.graph, payload)
                        .unwrap();
                assert_eq!(request.session_id.as_deref(), Some("recovered-session"));

                let callback_request =
                    matches!(expected, "addListener" | "open-stream" | "removeListener");
                if callback_request {
                    assert_eq!(request.subsystem.as_deref(), Some(CALLBACK_SUBSYSTEM));
                    if expected == "open-stream" {
                        assert!(request.argument.is_none());
                    } else {
                        let invocation = xmage_jboss_remoting::decode_internal_invocation(
                            &decoded.graph,
                            request.argument.unwrap(),
                        )
                        .unwrap();
                        assert_eq!(invocation.method_name, expected);
                    }
                } else {
                    assert_eq!(
                        request.subsystem.as_deref(),
                        Some(xmage_jboss_remoting::MAGE_SUBSYSTEM)
                    );
                    let invocation = xmage_jboss_remoting::decode_name_based_invocation(
                        &decoded.graph,
                        request.argument.unwrap(),
                    )
                    .unwrap();
                    assert_eq!(invocation.method_name, expected);
                }

                if expected == "getServerState" {
                    let state = server_state_fixture("recovered-session");
                    let root = *state.graph.roots().first().unwrap();
                    let serialized = xmage_java_ser::encode_stream(
                        &state.graph,
                        &[
                            xmage_java_ser::StreamItem::BlockData(vec![22]),
                            xmage_java_ser::StreamItem::Reset,
                            xmage_java_ser::StreamItem::Object(root),
                        ],
                        limits(),
                    )
                    .unwrap();
                    connection.send_serialized_stream(&serialized).unwrap();
                } else {
                    let mut response_builder = InvocationBuilder::new();
                    let result = if matches!(expected, "connectUser" | "connectSetUserData") {
                        Some(response_builder.add_boolean(true).unwrap())
                    } else {
                        None
                    };
                    response_builder
                        .build_response(Some("recovered-session"), false, result, None)
                        .unwrap()
                        .send(&mut connection)
                        .unwrap();
                }

                if expected == "open-stream" {
                    registered_tx.send(()).unwrap();
                }
            }
        });

        let new_secondary_server = thread::spawn(move || {
            let read_action = |stream: &mut TcpStream| {
                let mut header = [0u8; 3];
                stream.read_exact(&mut header).unwrap();
                let length = u16::from_be_bytes([header[1], header[2]]) as usize;
                let mut id = vec![0u8; length];
                stream.read_exact(&mut id).unwrap();
                (header[0], id)
            };

            let (mut control, _) = new_secondary_listener.accept().unwrap();
            assert_eq!(
                read_action(&mut control),
                (2, b"listener-recovered".to_vec())
            );
            registered_rx.recv_timeout(Duration::from_secs(2)).unwrap();
            control.write_all(&[1, 4]).unwrap();
            control.flush().unwrap();

            let (mut callback, _) = new_secondary_listener.accept().unwrap();
            assert_eq!(
                read_action(&mut callback),
                (4, b"listener-recovered".to_vec())
            );
            let mut stream_header = [0u8; 4];
            callback.read_exact(&mut stream_header).unwrap();
            assert_eq!(stream_header, [0xac, 0xed, 0x00, 0x05]);
            callback.write_all(&stream_header).unwrap();
            callback.flush().unwrap();

            let mut byte = [0u8; 1];
            let _ = callback.read(&mut byte);
        });

        let old_primary = RemotingConnection::connect(
            old_primary_address,
            Duration::from_secs(2),
            Duration::from_secs(2),
            limits(),
        )
        .unwrap();
        old_primary_server.join().unwrap();

        let mut session = MageServerRpcSession::new(old_primary, "stale-transport-session");
        let old_callback_transport = crate::callback_transport::CallbackTransport::connect(
            crate::callback_transport::CallbackTransportConfig::new(
                old_secondary_address,
                "listener-old",
                "127.0.0.1",
                45678,
                "old-callback-session",
            )
            .with_timeouts(Duration::from_secs(2), Duration::from_secs(2)),
        )
        .unwrap();

        let version = ClientMageVersion::new(1, 4, 64, "client-build", "V1");
        let preferences = MageUserData::default();
        let mut connected = session
            .reconnect_user_session_after_primary_loss(
                MageServerConnectionConfig::new(new_primary_address)
                    .with_timeouts(Duration::from_secs(2), Duration::from_secs(2)),
                old_callback_transport,
                crate::callback_transport::CallbackTransportConfig::new(
                    new_secondary_address,
                    "listener-recovered",
                    "127.0.0.1",
                    45678,
                    "recovered-session",
                )
                .with_timeouts(Duration::from_secs(2), Duration::from_secs(2)),
                UserLoginRequest {
                    username: "guest",
                    password: "password",
                    player_session_id: "recovered-session",
                    restore_session_id: Some("restore-session"),
                    version: &version,
                    user_id_str: Some("device-id"),
                    user_data: &preferences,
                },
            )
            .unwrap();

        assert_eq!(session.session_id(), "recovered-session");
        assert_eq!(
            connected.login.connect_user_response.result_boolean(),
            Some(true)
        );
        assert_eq!(connected.login.server_state.version.release, 64);
        assert_eq!(connected.login.user_data_accepted, Some(true));
        assert!(!connected.callback_transport.has_callback_socket());
        assert_eq!(
            connected
                .callback_transport
                .receive_control_command()
                .unwrap(),
            crate::jboss_remoting::BisocketCommand::Ping
        );
        assert_eq!(
            connected
                .callback_transport
                .receive_control_command()
                .unwrap(),
            crate::jboss_remoting::BisocketCommand::CreateCallbackSocket
        );
        assert!(connected.callback_transport.has_callback_socket());

        let removed = session
            .close_callback_transport(connected.callback_transport)
            .unwrap();
        assert!(!removed.is_exception());

        old_secondary_server.join().unwrap();
        new_primary_server.join().unwrap();
        new_secondary_server.join().unwrap();
    }

    #[test]
    fn recovers_callback_control_without_removing_authenticated_listener() {
        use std::io::{Read, Write};
        use std::net::TcpStream;
        use std::sync::mpsc;

        let primary_listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let primary_address = primary_listener.local_addr().unwrap();
        let secondary_listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let secondary_address = secondary_listener.local_addr().unwrap();
        let (registered_tx, registered_rx) = mpsc::channel::<usize>();

        let primary_server = thread::spawn(move || {
            let (stream, _) = primary_listener.accept().unwrap();
            let mut connection =
                RemotingConnection::handshake(stream, Duration::from_secs(2), limits()).unwrap();

            // The sole addListener is the initial login. Recovery sends
            // another empty CALLBACK stream-open but never removes/re-adds
            // the listener; the only removal is final orderly logout.
            let mut stream_open_count = 0usize;
            for expected in ["addListener", "open-stream", "open-stream", "removeListener"] {
                let record = connection.receive_record().unwrap();
                let RemotingRecord::Message {
                    payload, decoded, ..
                } = record
                else {
                    panic!("expected callback lifecycle InvocationRequest");
                };
                let request =
                    xmage_jboss_remoting::decode_invocation_request(&decoded.graph, payload)
                        .unwrap();
                assert_eq!(request.session_id.as_deref(), Some("callback-session"));
                assert_eq!(request.subsystem.as_deref(), Some(CALLBACK_SUBSYSTEM));

                if expected == "open-stream" {
                    assert!(request.argument.is_none());
                    assert!(request.locator.is_none());
                } else {
                    let invocation = xmage_jboss_remoting::decode_internal_invocation(
                        &decoded.graph,
                        request.argument.unwrap(),
                    )
                    .unwrap();
                    assert_eq!(invocation.method_name, expected);
                }

                let response = InvocationBuilder::new()
                    .build_response(Some("callback-session"), false, None, None)
                    .unwrap();
                response.send(&mut connection).unwrap();

                if expected == "open-stream" {
                    stream_open_count += 1;
                    registered_tx.send(stream_open_count).unwrap();
                }
            }
        });

        let secondary_server = thread::spawn(move || {
            let read_action = |stream: &mut TcpStream| {
                let mut header = [0u8; 3];
                stream.read_exact(&mut header).unwrap();
                let length = u16::from_be_bytes([header[1], header[2]]) as usize;
                let mut id = vec![0u8; length];
                stream.read_exact(&mut id).unwrap();
                (header[0], id)
            };
            let open_callback = |listener: &TcpListener| {
                let (mut callback, _) = listener.accept().unwrap();
                assert_eq!(
                    read_action(&mut callback),
                    (4, b"listener-recover".to_vec())
                );
                let mut stream_header = [0u8; 4];
                callback.read_exact(&mut stream_header).unwrap();
                assert_eq!(stream_header, [0xac, 0xed, 0x00, 0x05]);
                callback.write_all(&stream_header).unwrap();
                callback.flush().unwrap();
                callback
            };

            let (mut first_control, _) = secondary_listener.accept().unwrap();
            assert_eq!(
                read_action(&mut first_control),
                (2, b"listener-recover".to_vec())
            );
            assert_eq!(
                registered_rx.recv_timeout(Duration::from_secs(2)).unwrap(),
                1
            );
            first_control.write_all(&[1, 4]).unwrap();
            first_control.flush().unwrap();
            let first_callback = open_callback(&secondary_listener);

            // The client closes the old action-4 and action-2 sockets, then
            // replaces the server's control socket with JBoss action 3.
            let mut byte = [0u8; 1];
            assert_eq!(first_control.read(&mut byte).unwrap(), 0);
            drop(first_callback);

            let (mut second_control, _) = secondary_listener.accept().unwrap();
            assert_eq!(
                read_action(&mut second_control),
                (3, b"listener-recover".to_vec())
            );
            // Wait until the client re-opens the CALLBACK stream on the
            // primary RPC. This triggers action-4 creation for the existing
            // listener without a second addListener registration.
            assert_eq!(
                registered_rx.recv_timeout(Duration::from_secs(2)).unwrap(),
                2
            );
            second_control.write_all(&[1, 4]).unwrap();
            second_control.flush().unwrap();
            let second_callback = open_callback(&secondary_listener);

            assert_eq!(second_control.read(&mut byte).unwrap(), 0);
            drop(second_callback);
        });

        let primary = RemotingConnection::connect(
            primary_address,
            Duration::from_secs(2),
            Duration::from_secs(2),
            limits(),
        )
        .unwrap();
        // After callback-first login, the primary MageServer client and
        // callback listener share the authenticated player session ID.
        let mut session = MageServerRpcSession::new(primary, "callback-session");
        let config = crate::callback_transport::CallbackTransportConfig::new(
            secondary_address,
            "listener-recover",
            "127.0.0.1",
            45678,
            "callback-session",
        )
        .with_timeouts(Duration::from_secs(2), Duration::from_secs(2));

        let (mut transport, initial_registration) =
            session.establish_callback_transport(config).unwrap();
        assert!(!initial_registration.add_listener_response.is_exception());
        assert!(!initial_registration.stream_open_response.is_exception());
        assert!(transport.listener_registered());
        assert_eq!(
            transport.receive_control_command().unwrap(),
            xmage_jboss_remoting::BisocketCommand::Ping
        );
        assert_eq!(
            transport.receive_control_command().unwrap(),
            xmage_jboss_remoting::BisocketCommand::CreateCallbackSocket
        );
        assert!(transport.has_callback_socket());

        let expected_message_id = transport.expected_message_id();
        session.recover_callback_transport(&mut transport).unwrap();
        assert!(transport.listener_registered());
        assert_eq!(transport.expected_message_id(), expected_message_id);
        assert!(!transport.has_callback_socket());

        assert_eq!(
            transport.receive_control_command().unwrap(),
            xmage_jboss_remoting::BisocketCommand::Ping
        );
        assert_eq!(
            transport.receive_control_command().unwrap(),
            xmage_jboss_remoting::BisocketCommand::CreateCallbackSocket
        );
        assert!(transport.has_callback_socket());

        let removed = session.close_callback_transport(transport).unwrap();
        assert!(!removed.is_exception());

        primary_server.join().unwrap();
        secondary_server.join().unwrap();
    }

    #[test]
    fn registers_opens_and_removes_bisocket_callback_listener() {
        let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let address = listener.local_addr().unwrap();

        let server = thread::spawn(move || {
            let (stream, _) = listener.accept().unwrap();
            let mut connection =
                RemotingConnection::handshake(stream, Duration::from_secs(2), limits()).unwrap();

            let add_listener = connection.receive_record().unwrap();
            let RemotingRecord::Message {
                payload, decoded, ..
            } = add_listener
            else {
                panic!("expected addListener InvocationRequest");
            };
            let request =
                xmage_jboss_remoting::decode_invocation_request(&decoded.graph, payload).unwrap();
            assert_eq!(request.session_id.as_deref(), Some("callback-session"));
            assert_eq!(request.subsystem.as_deref(), Some(CALLBACK_SUBSYSTEM));

            let invocation = xmage_jboss_remoting::decode_internal_invocation(
                &decoded.graph,
                request.argument.unwrap(),
            )
            .unwrap();
            assert_eq!(invocation.method_name, "addListener");
            assert!(invocation.parameters.is_empty());

            let locator = xmage_jboss_remoting::decode_invoker_locator(
                &decoded.graph,
                request.locator.unwrap(),
            )
            .unwrap();
            assert_eq!(locator.protocol.as_deref(), Some("bisocket"));
            assert_eq!(locator.host.as_deref(), Some("127.0.0.1"));
            assert_eq!(locator.port, 45678);
            assert_eq!(locator.path.as_deref(), Some("callback"));

            let Some(ValueNode::Object { class_data }) =
                decoded.graph.node(request.request_payload.unwrap())
            else {
                panic!("addListener requestPayload should be a HashMap");
            };
            assert_eq!(class_data.last().unwrap().custom_data.len(), 5);
            assert!(request.return_payload.is_none());

            let response = InvocationBuilder::new()
                .build_response(Some("callback-session"), false, None, None)
                .unwrap();
            response.send(&mut connection).unwrap();

            let open_stream = connection.receive_record().unwrap();
            let RemotingRecord::Message {
                payload, decoded, ..
            } = open_stream
            else {
                panic!("expected callback stream-open InvocationRequest");
            };
            let request =
                xmage_jboss_remoting::decode_invocation_request(&decoded.graph, payload).unwrap();
            assert_eq!(request.session_id.as_deref(), Some("callback-session"));
            assert_eq!(request.subsystem.as_deref(), Some(CALLBACK_SUBSYSTEM));
            assert!(request.argument.is_none());
            assert!(request.locator.is_none());
            assert!(request.request_payload.is_none());
            assert!(request.return_payload.is_none());

            let response = InvocationBuilder::new()
                .build_response(Some("callback-session"), false, None, None)
                .unwrap();
            response.send(&mut connection).unwrap();

            let remove_listener = connection.receive_record().unwrap();
            let RemotingRecord::Message {
                payload, decoded, ..
            } = remove_listener
            else {
                panic!("expected removeListener InvocationRequest");
            };
            let request =
                xmage_jboss_remoting::decode_invocation_request(&decoded.graph, payload).unwrap();
            assert_eq!(request.session_id.as_deref(), Some("callback-session"));
            assert_eq!(request.subsystem.as_deref(), Some(CALLBACK_SUBSYSTEM));
            let invocation = xmage_jboss_remoting::decode_internal_invocation(
                &decoded.graph,
                request.argument.unwrap(),
            )
            .unwrap();
            assert_eq!(invocation.method_name, "removeListener");
            assert!(invocation.parameters.is_empty());
            let Some(ValueNode::Object { class_data }) =
                decoded.graph.node(request.request_payload.unwrap())
            else {
                panic!("removeListener requestPayload should be a HashMap");
            };
            assert_eq!(class_data.last().unwrap().custom_data.len(), 3);
            assert!(request.locator.is_none());
            assert!(request.return_payload.is_none());

            let response = InvocationBuilder::new()
                .build_response(Some("callback-session"), false, None, None)
                .unwrap();
            response.send(&mut connection).unwrap();
        });

        let connection = RemotingConnection::connect(
            address,
            Duration::from_secs(2),
            Duration::from_secs(2),
            limits(),
        )
        .unwrap();
        let mut session = MageServerRpcSession::new(connection, "transporter-session");

        let (registered, opened) = session
            .register_callback_listener("listener-123", "127.0.0.1", 45678, "callback-session")
            .unwrap();
        assert!(!registered.is_exception());
        assert!(!opened.is_exception());

        let removed = session
            .remove_callback_listener("listener-123", "callback-session")
            .unwrap();
        assert!(!removed.is_exception());

        server.join().unwrap();
    }

    #[test]
    fn reports_uncertain_listener_state_when_callback_stream_open_loses_transport() {
        let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let address = listener.local_addr().unwrap();

        let server = thread::spawn(move || {
            let (stream, _) = listener.accept().unwrap();
            let mut connection =
                RemotingConnection::handshake(stream, Duration::from_secs(2), limits()).unwrap();

            let add_listener = connection.receive_record().unwrap();
            let RemotingRecord::Message { payload, decoded, .. } = add_listener else {
                panic!("expected addListener request");
            };
            let request =
                xmage_jboss_remoting::decode_invocation_request(&decoded.graph, payload).unwrap();
            assert_eq!(request.session_id.as_deref(), Some("callback-session"));
            InvocationBuilder::new()
                .build_response(Some("callback-session"), false, None, None)
                .unwrap()
                .send(&mut connection)
                .unwrap();

            let open_stream = connection.receive_record().unwrap();
            let RemotingRecord::Message { payload, decoded, .. } = open_stream else {
                panic!("expected callback stream-open request");
            };
            let request =
                xmage_jboss_remoting::decode_invocation_request(&decoded.graph, payload).unwrap();
            assert_eq!(request.session_id.as_deref(), Some("callback-session"));
            assert!(request.argument.is_none());

            // The listener is already registered. Lose the stream-open response
            // transport before returning an acknowledgement.
            connection.shutdown();
        });

        let connection = RemotingConnection::connect(
            address,
            Duration::from_secs(2),
            Duration::from_secs(2),
            limits(),
        )
        .unwrap();
        let mut session = MageServerRpcSession::new(connection, "transport-session");
        let error = session
            .register_callback_listener(
                "listener-incomplete",
                "127.0.0.1",
                45678,
                "callback-session",
            )
            .unwrap_err();

        assert!(matches!(
            error,
            RpcError::CallbackRegistrationIncomplete {
                operation: "open callback stream",
                failure,
            } if matches!(*failure, RpcError::Connection(ConnectionError::Closed))
        ));
        server.join().unwrap();
    }

    #[test]
    fn reports_failed_listener_rollback_after_callback_stream_rejection() {
        let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let address = listener.local_addr().unwrap();

        let server = thread::spawn(move || {
            let (stream, _) = listener.accept().unwrap();
            let mut connection =
                RemotingConnection::handshake(stream, Duration::from_secs(2), limits()).unwrap();

            let add_listener = connection.receive_record().unwrap();
            let RemotingRecord::Message { payload, decoded, .. } = add_listener else {
                panic!("expected addListener request");
            };
            let request =
                xmage_jboss_remoting::decode_invocation_request(&decoded.graph, payload).unwrap();
            let invocation = xmage_jboss_remoting::decode_internal_invocation(
                &decoded.graph,
                request.argument.unwrap(),
            )
            .unwrap();
            assert_eq!(invocation.method_name, "addListener");
            InvocationBuilder::new()
                .build_response(Some("callback-session"), false, None, None)
                .unwrap()
                .send(&mut connection)
                .unwrap();

            let stream_open = connection.receive_record().unwrap();
            let RemotingRecord::Message { payload, decoded, .. } = stream_open else {
                panic!("expected callback stream-open request");
            };
            let request =
                xmage_jboss_remoting::decode_invocation_request(&decoded.graph, payload).unwrap();
            assert!(request.argument.is_none());
            InvocationBuilder::new()
                .build_response(Some("callback-session"), true, None, None)
                .unwrap()
                .send(&mut connection)
                .unwrap();

            let remove_listener = connection.receive_record().unwrap();
            let RemotingRecord::Message { payload, decoded, .. } = remove_listener else {
                panic!("expected removeListener rollback request");
            };
            let request =
                xmage_jboss_remoting::decode_invocation_request(&decoded.graph, payload).unwrap();
            let invocation = xmage_jboss_remoting::decode_internal_invocation(
                &decoded.graph,
                request.argument.unwrap(),
            )
            .unwrap();
            assert_eq!(invocation.method_name, "removeListener");
            InvocationBuilder::new()
                .build_response(Some("callback-session"), true, None, None)
                .unwrap()
                .send(&mut connection)
                .unwrap();
        });

        let connection = RemotingConnection::connect(
            address,
            Duration::from_secs(2),
            Duration::from_secs(2),
            limits(),
        )
        .unwrap();
        let mut session = MageServerRpcSession::new(connection, "transport-session");
        let error = session
            .register_callback_listener(
                "listener-rollback",
                "127.0.0.1",
                45678,
                "callback-session",
            )
            .unwrap_err();

        assert!(matches!(
            error,
            RpcError::CallbackRegistrationCleanupFailed { .. }
        ));
        server.join().unwrap();
    }

    #[test]
    fn rejects_response_with_missing_session_id_when_one_is_required() {
        let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let address = listener.local_addr().unwrap();

        let server = thread::spawn(move || {
            let (stream, _) = listener.accept().unwrap();
            let mut connection =
                RemotingConnection::handshake(stream, Duration::from_secs(2), limits()).unwrap();
            let _ = connection.receive_record().unwrap();

            let mut builder = InvocationBuilder::new();
            let result = builder.add_string("pong").unwrap();
            let response = builder
                .build_response(None, false, Some(result), None)
                .unwrap();
            response.send(&mut connection).unwrap();
        });

        let connection = RemotingConnection::connect(
            address,
            Duration::from_secs(2),
            Duration::from_secs(2),
            limits(),
        )
        .unwrap();
        let mut session = MageServerRpcSession::new(connection, "expected-session");

        let error = session
            .call(
                "ping",
                &[
                    RpcArgument::String("player".into()),
                    RpcArgument::String("session".into()),
                ],
            )
            .unwrap_err();
        assert!(matches!(
            error,
            RpcError::SessionIdMismatch {
                expected,
                actual: None,
            } if expected == "expected-session"
        ));
        server.join().unwrap();
    }

    #[test]
    fn rejects_response_for_a_different_session_id() {
        let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let address = listener.local_addr().unwrap();

        let server = thread::spawn(move || {
            let (stream, _) = listener.accept().unwrap();
            let mut connection =
                RemotingConnection::handshake(stream, Duration::from_secs(2), limits()).unwrap();
            let _ = connection.receive_record().unwrap();

            let mut builder = InvocationBuilder::new();
            let result = builder.add_string("pong").unwrap();
            let response = builder
                .build_response(Some("wrong-session"), false, Some(result), None)
                .unwrap();
            response.send(&mut connection).unwrap();
        });

        let connection = RemotingConnection::connect(
            address,
            Duration::from_secs(2),
            Duration::from_secs(2),
            limits(),
        )
        .unwrap();
        let mut session = MageServerRpcSession::new(connection, "expected-session");

        let error = session
            .call(
                "ping",
                &[
                    RpcArgument::String("player".into()),
                    RpcArgument::String("session".into()),
                ],
            )
            .unwrap_err();
        assert!(matches!(error, RpcError::SessionIdMismatch { .. }));
        server.join().unwrap();
    }
}
