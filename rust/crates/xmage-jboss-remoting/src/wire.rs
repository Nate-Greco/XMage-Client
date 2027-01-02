//! JBoss InvocationRequest/Response and NameBasedInvocation wire objects.
//!
//! Class descriptors and field order are resolved from the generated pinned
//! XMage schema. This avoids stale handwritten serialVersionUID values.

use std::collections::{HashMap, HashSet};
use std::fmt;

use xmage_java_ser::{
    ArrayElements, ClassData, ClassDescriptor, ClassField, ClassId, CustomData, DecodeLimits,
    FieldValue, GraphBuilder, GraphError, JavaString, NodeId, ObjectGraph, PrimitiveValue,
    StreamItem, ValueNode, encode_stream,
};

use crate::connection::{ConnectionError, RemotingConnection};

const VERSION: u8 = 22;
const INVOCATION_REQUEST: &str = "org.jboss.remoting.InvocationRequest";
const INVOCATION_RESPONSE: &str = "org.jboss.remoting.InvocationResponse";
const INVOKER_LOCATOR: &str = "org.jboss.remoting.InvokerLocator";
const REMOTE_INVOCATION: &str = "org.jboss.remoting.invocation.RemoteInvocation";
const NAME_BASED_INVOCATION: &str = "org.jboss.remoting.invocation.NameBasedInvocation";
const HASH_MAP: &str = "java.util.HashMap";
const CLIENT_HOLDER: &str = "org.jboss.remoting.ClientHolder";
const OBJECT_ARRAY: &str = "[Ljava.lang.Object;";
const STRING_ARRAY: &str = "[Ljava.lang.String;";

fn locator_uri_host(host: &str) -> String {
    if host.contains(':') && !(host.starts_with('[') && host.ends_with(']')) {
        format!("[{host}]")
    } else {
        host.to_owned()
    }
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub enum WireError {
    UnknownClass(String),
    Graph(GraphError),
    UnknownServerMethod(String),
    AmbiguousServerMethod {
        method: String,
        matches: usize,
    },
    InvalidArgumentCount {
        expected: usize,
        actual: usize,
    },
    ArgumentTypeMismatch {
        index: usize,
        expected: String,
        actual: &'static str,
    },
    InvalidEnumConstant {
        class: String,
        constant: String,
    },
    WrongRootType {
        expected: String,
        actual: String,
    },
    MissingField {
        class: String,
        field: String,
    },
    WrongFieldType {
        class: String,
        field: String,
    },
    InvalidArrayElement {
        class: String,
        index: usize,
    },
    InvalidUtf16,
}

impl fmt::Display for WireError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::UnknownClass(name) => write!(f, "class {name} is not in the pinned XMage schema"),
            Self::Graph(error) => write!(f, "invalid Java object graph: {error:?}"),
            Self::UnknownServerMethod(method) => {
                write!(f, "MageServer method {method} is not in the pinned schema")
            }
            Self::AmbiguousServerMethod { method, matches } => write!(
                f,
                "MageServer method {method} has {matches} compatible overloads; provide an explicit signature"
            ),
            Self::InvalidArgumentCount { expected, actual } => {
                write!(
                    f,
                    "invocation expected {expected} arguments but got {actual}"
                )
            }
            Self::ArgumentTypeMismatch {
                index,
                expected,
                actual,
            } => {
                write!(f, "argument {index} expected {expected}, got {actual}")
            }
            Self::InvalidEnumConstant { class, constant } => {
                write!(f, "{constant} is not a constant of Java enum {class}")
            }
            Self::WrongRootType { expected, actual } => {
                write!(f, "expected {expected}, got {actual}")
            }
            Self::MissingField { class, field } => write!(f, "missing field {class}.{field}"),
            Self::WrongFieldType { class, field } => {
                write!(f, "unexpected type for {class}.{field}")
            }
            Self::InvalidArrayElement { class, index } => {
                write!(f, "invalid element {index} in {class}")
            }
            Self::InvalidUtf16 => f.write_str("Java string contains an unpaired UTF-16 surrogate"),
        }
    }
}

impl std::error::Error for WireError {}

impl From<GraphError> for WireError {
    fn from(value: GraphError) -> Self {
        Self::Graph(value)
    }
}

/// Per-turn or per-opponent priority-step settings carried in UserData.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct SkipPriorityStepsSettings {
    pub upkeep: bool,
    pub draw: bool,
    pub main1: bool,
    pub before_combat: bool,
    pub end_of_combat: bool,
    pub main2: bool,
    pub end_of_turn: bool,
}

impl Default for SkipPriorityStepsSettings {
    fn default() -> Self {
        Self {
            upkeep: false,
            draw: false,
            main1: true,
            before_combat: false,
            end_of_combat: false,
            main2: true,
            end_of_turn: false,
        }
    }
}

/// Compound priority settings matching mage.players.net.UserSkipPrioritySteps.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct UserSkipPriorityStepsSettings {
    pub stop_on_declare_attackers: bool,
    pub stop_on_declare_blockers_with_zero_permanents: bool,
    pub stop_on_declare_blockers_with_any_permanents: bool,
    pub stop_on_all_main_phases: bool,
    pub stop_on_all_end_phases: bool,
    pub stop_on_stack_new_objects: bool,
    pub opponent_turn: SkipPriorityStepsSettings,
    pub your_turn: SkipPriorityStepsSettings,
}

impl Default for UserSkipPriorityStepsSettings {
    fn default() -> Self {
        Self {
            stop_on_declare_attackers: true,
            stop_on_declare_blockers_with_zero_permanents: false,
            stop_on_declare_blockers_with_any_permanents: true,
            stop_on_all_main_phases: true,
            stop_on_all_end_phases: true,
            stop_on_stack_new_objects: true,
            opponent_turn: SkipPriorityStepsSettings::default(),
            your_turn: SkipPriorityStepsSettings::default(),
        }
    }
}

/// Serializable user preferences sent through MageServer.connectSetUserData.
///
/// Defaults reproduce UserData.getDefaultUserDataView() in the pinned
/// XMage 1.4.64-V1 source. Server-owned history/rating/request-tracking fields
/// are filled with their constructor defaults by the builder.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct MageUserData {
    pub avatar_id: i32,
    pub allow_request_show_hand_cards: bool,
    pub confirm_empty_mana_pool: bool,
    pub user_skip_priority_steps: UserSkipPriorityStepsSettings,
    pub flag_name: String,
    pub ask_move_to_grave_order: bool,
    pub mana_pool_automatic: bool,
    pub mana_pool_automatic_restricted: bool,
    pub pass_priority_cast: bool,
    pub pass_priority_activation: bool,
    pub auto_order_trigger: bool,
    pub auto_target_level: i32,
    pub use_same_settings_for_replacement_effects: bool,
    pub use_first_mana_ability: bool,
    /// Java UserData.userIdStr (distinct from connectSetUserData's userIdStr).
    pub user_id_str: String,
}

impl Default for MageUserData {
    fn default() -> Self {
        Self {
            avatar_id: 0,
            allow_request_show_hand_cards: false,
            confirm_empty_mana_pool: true,
            user_skip_priority_steps: UserSkipPriorityStepsSettings::default(),
            flag_name: "world.png".to_owned(),
            ask_move_to_grave_order: false,
            mana_pool_automatic: true,
            mana_pool_automatic_restricted: true,
            pass_priority_cast: false,
            pass_priority_activation: false,
            auto_order_trigger: true,
            auto_target_level: 1,
            use_same_settings_for_replacement_effects: true,
            use_first_mana_ability: false,
            user_id_str: String::new(),
        }
    }
}

/// Values required to serialize a schema-pinned MatchOptions object.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct MatchOptionsConfig {
    pub name: String,
    pub password: Option<String>,
    pub game_type: String,
    pub deck_type: String,
    pub player_types: Vec<String>,
    pub skill_level: String,
    pub match_time_limit: String,
    pub match_buffer_time: String,
    pub mulligan_type: String,
    pub rated: bool,
    pub spectators_allowed: bool,
    pub limited: bool,
    pub multi_player: bool,
    pub wins_needed: i32,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct LimitedOptionsConfig {
    pub construction_time: i32,
    pub is_jumpstart: bool,
    pub is_random: bool,
    pub is_reshuffled: bool,
    pub is_rich_man: bool,
    pub number_boosters: i32,
    pub draft_cube_name: Option<String>,
    pub jumpstart_packs: Option<String>,
    pub sets: Vec<String>,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct TournamentOptionsConfig {
    pub minimum_rating: i32,
    pub number_rounds: i32,
    pub plane_chase: bool,
    pub quit_ratio: i32,
    pub watching_allowed: bool,
    pub limited_options: Option<LimitedOptionsConfig>,
    pub match_options: MatchOptionsConfig,
    pub name: String,
    pub password: Option<String>,
    pub player_types: Vec<String>,
    pub tournament_type: String,
}

/// One schema-backed entry in Mage's DeckCardLists DTO.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct DeckCardEntry {
    pub amount: i32,
    pub card_name: String,
    pub set_code: String,
    pub card_number: String,
}

/// An argument to a MageServer Java method. Primitive parameters are boxed in
/// the Object[] carried by NameBasedInvocation.
#[derive(Clone, Debug, Eq, PartialEq)]
pub enum RpcArgument {
    Null,
    String(String),
    Boolean(bool),
    Integer(i32),
    Long(i64),
    Uuid(u128),
    /// A schema-validated Java enum constant, such as mage.constants.ManaType.BLUE.
    Enum {
        class_name: String,
        constant: String,
    },
    /// A Set of Java UUID values. The builder emits a real LinkedHashSet
    /// rather than passing a JSON array as an incorrectly typed Object[].
    UuidSet(Vec<u128>),
    MageVersion {
        major: i32,
        minor: i32,
        release: i32,
        build_time: String,
        release_info: String,
    },
    DeckCardLists {
        name: String,
        author: String,
        cards: Vec<DeckCardEntry>,
        sideboard: Vec<DeckCardEntry>,
    },
    UserData(Box<MageUserData>),
    MatchOptions(Box<MatchOptionsConfig>),
    TournamentOptions(Box<TournamentOptionsConfig>),
    /// A Java object node already created by the same InvocationBuilder.
    Existing(NodeId),
}

impl RpcArgument {
    fn matches_java_type(&self, java_type: &str) -> bool {
        // Every supported variant is serialized as its concrete Java object
        // type, so it is assignable to Object without losing type information.
        if java_type == "java.lang.Object" {
            return true;
        }
        match self {
            Self::Null => !matches!(
                java_type,
                "boolean" | "byte" | "char" | "short" | "int" | "long" | "float" | "double"
            ),
            Self::Existing(_) => false,
            Self::String(_) => java_type == "java.lang.String",
            Self::Boolean(_) => matches!(java_type, "boolean" | "java.lang.Boolean"),
            Self::Integer(_) => matches!(java_type, "int" | "java.lang.Integer"),
            Self::Long(_) => matches!(java_type, "long" | "java.lang.Long"),
            Self::Uuid(_) => java_type == "java.util.UUID",
            Self::Enum { class_name, .. } => java_type == class_name,
            Self::UuidSet(_) => {
                matches!(java_type, "java.util.Set" | "java.util.Collection")
            }
            Self::MageVersion { .. } => java_type == "mage.utils.MageVersion",
            Self::DeckCardLists { .. } => java_type == "mage.cards.decks.DeckCardLists",
            Self::UserData(_) => java_type == "mage.players.net.UserData",
            Self::MatchOptions(_) => java_type == "mage.game.match.MatchOptions",
            Self::TournamentOptions(_) => java_type == "mage.game.tournament.TournamentOptions",
        }
    }

    fn kind(&self) -> &'static str {
        match self {
            Self::Null => "null",
            Self::String(_) => "String",
            Self::Boolean(_) => "Boolean",
            Self::Integer(_) => "Integer",
            Self::Long(_) => "Long",
            Self::Uuid(_) => "UUID",
            Self::Enum { .. } => "Java enum",
            Self::UuidSet(_) => "UUID set",
            Self::MageVersion { .. } => "MageVersion",
            Self::DeckCardLists { .. } => "DeckCardLists",
            Self::UserData(_) => "UserData",
            Self::MatchOptions(_) => "MatchOptions",
            Self::TournamentOptions(_) => "TournamentOptions",
            Self::Existing(_) => "existing object",
        }
    }
}

/// A complete version/reset/object record ready for RemotingConnection.
#[derive(Clone, Debug)]
pub struct RemotingMessage {
    pub graph: ObjectGraph,
    pub root: NodeId,
}

impl RemotingMessage {
    pub fn stream_items(&self) -> [StreamItem; 3] {
        [
            StreamItem::BlockData(vec![VERSION]),
            StreamItem::Reset,
            StreamItem::Object(self.root),
        ]
    }

    pub fn encode(&self, limits: DecodeLimits) -> Result<Vec<u8>, xmage_java_ser::JavaSerError> {
        encode_stream(&self.graph, &self.stream_items(), limits)
    }

    pub fn send(&self, connection: &mut RemotingConnection) -> Result<(), ConnectionError> {
        connection.send_message(&self.graph, &self.stream_items())
    }
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct InvocationRequestView {
    pub session_id: Option<String>,
    pub subsystem: Option<String>,
    pub argument: Option<NodeId>,
    pub locator: Option<NodeId>,
    pub request_payload: Option<NodeId>,
    pub return_payload: Option<NodeId>,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct InvocationResponseView {
    pub session_id: Option<String>,
    pub is_exception: bool,
    pub result: Option<NodeId>,
    pub payload: Option<NodeId>,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct NameBasedInvocationView {
    pub method_name: String,
    pub parameters: Vec<Option<NodeId>>,
    pub signature: Vec<String>,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct InvokerLocatorView {
    pub protocol: Option<String>,
    pub host: Option<String>,
    pub port: i32,
    pub path: Option<String>,
    pub original_url: Option<String>,
    pub query: Option<String>,
    pub uri: Option<String>,
    pub parameters: Option<NodeId>,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct InternalInvocationView {
    pub method_name: String,
    pub parameters: Vec<Option<NodeId>>,
}

#[derive(Default)]
struct ClassValues {
    name: String,
    fields: HashMap<String, FieldValue>,
    custom_data: Vec<CustomData>,
}

/// Constructs JBoss Remoting wire objects. Every serializable descriptor is
/// fetched from xmage_protocol::generated at build time.
pub struct InvocationBuilder {
    graph: GraphBuilder,
    class_ids: HashMap<String, ClassId>,
    enum_ids: HashMap<(String, String), NodeId>,
}

impl Default for InvocationBuilder {
    fn default() -> Self {
        Self::new()
    }
}

impl InvocationBuilder {
    pub fn new() -> Self {
        Self {
            graph: GraphBuilder::new(),
            class_ids: HashMap::new(),
            enum_ids: HashMap::new(),
        }
    }

    fn class_matches_java_type(&self, class: ClassId, java_type: &str) -> bool {
        if java_type == "java.lang.Object" {
            return true;
        }
        let mut current = Some(class);
        while let Some(class_id) = current {
            let Some(descriptor) = self.graph.class_descriptor(class_id) else {
                return false;
            };
            if descriptor.name == java_type {
                return true;
            }
            current = descriptor.superclass;
        }
        false
    }

    fn argument_matches_java_type(&self, argument: &RpcArgument, java_type: &str) -> bool {
        match argument {
            RpcArgument::Existing(node) => match self.graph.node_value(*node) {
                Some(ValueNode::String(_)) => {
                    matches!(java_type, "java.lang.String" | "java.lang.Object")
                }
                Some(ValueNode::Enum { class, .. }) => {
                    self.class_matches_java_type(*class, java_type)
                }
                Some(ValueNode::Array { class, .. }) => {
                    matches!(
                        java_type,
                        "java.lang.Object" | "java.lang.Cloneable" | "java.io.Serializable"
                    ) || self.class_matches_java_type(*class, java_type)
                }
                Some(ValueNode::Class(_)) => {
                    matches!(java_type, "java.lang.Class" | "java.lang.Object")
                }
                Some(ValueNode::Object { class_data }) => class_data
                    .last()
                    .is_some_and(|data| self.class_matches_java_type(data.class, java_type)),
                None => false,
            },
            _ => argument.matches_java_type(java_type),
        }
    }

    pub fn add_string(&mut self, value: impl Into<String>) -> Result<NodeId, WireError> {
        let node = self.graph.reserve_node()?;
        self.graph
            .define_node(node, ValueNode::String(JavaString::from(value.into())))?;
        Ok(node)
    }

    pub fn add_integer(&mut self, value: i32) -> Result<NodeId, WireError> {
        let fields = HashMap::from([(
            "value".to_owned(),
            FieldValue::Primitive(PrimitiveValue::Int(value)),
        )]);
        self.add_object(
            "java.lang.Integer",
            vec![ClassValues {
                name: "java.lang.Integer".into(),
                fields,
                custom_data: vec![],
            }],
        )
    }

    pub fn add_boolean(&mut self, value: bool) -> Result<NodeId, WireError> {
        let fields = HashMap::from([(
            "value".to_owned(),
            FieldValue::Primitive(PrimitiveValue::Boolean(value)),
        )]);
        self.add_object(
            "java.lang.Boolean",
            vec![ClassValues {
                name: "java.lang.Boolean".into(),
                fields,
                custom_data: vec![],
            }],
        )
    }

    pub fn add_long(&mut self, value: i64) -> Result<NodeId, WireError> {
        let fields = HashMap::from([(
            "value".to_owned(),
            FieldValue::Primitive(PrimitiveValue::Long(value)),
        )]);
        self.add_object(
            "java.lang.Long",
            vec![ClassValues {
                name: "java.lang.Long".into(),
                fields,
                custom_data: vec![],
            }],
        )
    }

    /// Add XMage's version DTO using the exact pinned descriptor. This is
    /// required by MageServer.connectUser and can be passed as RpcArgument::Existing.
    /// Build the serializable JBoss InvokerLocator DTO using the pinned schema.
    /// Unspecified optional locator fields are left null.
    pub fn add_invoker_locator(
        &mut self,
        protocol: &str,
        host: &str,
        port: i32,
        path: &str,
        parameters: &[(String, String)],
    ) -> Result<NodeId, WireError> {
        // Match JBoss InvokerLocator(protocol, host, port, path, parameters).
        // JBoss serializes these constructor-populated fields as part of the
        // locator. Leaving them null produces a structurally valid Java object
        // that fails when the server calls locator methods during addListener.
        let parameter_node = self.add_hash_map(parameters)?;
        let home_host = self.add_string(host)?;
        let home = self.add_object(
            "org.jboss.remoting.Home",
            vec![ClassValues {
                name: "org.jboss.remoting.Home".into(),
                fields: HashMap::from([
                    (
                        "port".to_owned(),
                        FieldValue::Primitive(PrimitiveValue::Int(port)),
                    ),
                    ("host".to_owned(), FieldValue::Reference(Some(home_host))),
                ]),
                custom_data: vec![],
            }],
        )?;
        let homes = self.add_array_list(&[home])?;
        let connect_homes = self.add_array_list(&[home])?;

        let normalized_path = path.trim_start_matches('/');
        let port_suffix = if port > -1 {
            format!(":{port}")
        } else {
            String::new()
        };
        let mut sorted_parameters = parameters.to_vec();
        sorted_parameters.sort_by(|left, right| left.0.cmp(&right.0));
        let query_suffix = if sorted_parameters.is_empty() {
            String::new()
        } else {
            let values = sorted_parameters
                .iter()
                .map(|(key, value)| {
                    if value.is_empty() {
                        key.clone()
                    } else {
                        format!("{key}={value}")
                    }
                })
                .collect::<Vec<_>>()
                .join("&");
            format!("?{values}")
        };
        let uri = format!(
            "{protocol}://{}{port_suffix}/{normalized_path}{query_suffix}",
            locator_uri_host(host)
        );

        let protocol_node = self.add_string(protocol)?;
        let host_node = self.add_string(host)?;
        let path_node = self.add_string(normalized_path)?;
        let original_url_node = self.add_string(uri.clone())?;
        let uri_node = self.add_string(uri)?;

        let fields = HashMap::from([
            (
                "connectHomes".to_owned(),
                FieldValue::Reference(Some(connect_homes)),
            ),
            ("homeInUse".to_owned(), FieldValue::Reference(Some(home))),
            ("homes".to_owned(), FieldValue::Reference(Some(homes))),
            ("host".to_owned(), FieldValue::Reference(Some(host_node))),
            (
                "originalURL".to_owned(),
                FieldValue::Reference(Some(original_url_node)),
            ),
            (
                "parameters".to_owned(),
                FieldValue::Reference(Some(parameter_node)),
            ),
            ("path".to_owned(), FieldValue::Reference(Some(path_node))),
            (
                "protocol".to_owned(),
                FieldValue::Reference(Some(protocol_node)),
            ),
            (
                "port".to_owned(),
                FieldValue::Primitive(PrimitiveValue::Int(port)),
            ),
            ("query".to_owned(), FieldValue::Reference(None)),
            ("uri".to_owned(), FieldValue::Reference(Some(uri_node))),
        ]);
        self.add_object(
            INVOKER_LOCATOR,
            vec![ClassValues {
                name: INVOKER_LOCATOR.into(),
                fields,
                custom_data: vec![],
            }],
        )
    }

    fn add_array_list(&mut self, elements: &[NodeId]) -> Result<NodeId, WireError> {
        let size = i32::try_from(elements.len()).unwrap_or(i32::MAX);
        let mut custom_data = Vec::with_capacity(elements.len() + 1);
        // java.util.ArrayList.writeObject writes its default fields, then an
        // explicit size block, then each element reference.
        custom_data.push(CustomData::Block(size.to_be_bytes().to_vec()));
        custom_data.extend(elements.iter().copied().map(CustomData::Value));
        self.add_object(
            "java.util.ArrayList",
            vec![ClassValues {
                name: "java.util.ArrayList".into(),
                fields: HashMap::from([(
                    "size".to_owned(),
                    FieldValue::Primitive(PrimitiveValue::Int(size)),
                )]),
                custom_data,
            }],
        )
    }

    /// Build XMage's UUID Set arguments as a real Java LinkedHashSet.
    pub fn add_uuid_set(&mut self, values: &[u128]) -> Result<NodeId, WireError> {
        let mut seen = HashSet::with_capacity(values.len());
        let mut elements = Vec::with_capacity(values.len());
        for value in values {
            if seen.insert(*value) {
                elements.push(self.add_uuid(*value)?);
            }
        }
        self.add_linked_hash_set(&elements)
    }

    fn add_linked_hash_set(&mut self, elements: &[NodeId]) -> Result<NodeId, WireError> {
        let size = i32::try_from(elements.len()).unwrap_or(i32::MAX);
        // Match NewTableDialog's IgnoreList.getIgnoredUsers(), which returns
        // LinkedHashSet even when the per-server ignore list is empty.
        let mut block = Vec::with_capacity(12);
        block.extend_from_slice(&16_i32.to_be_bytes());
        block.extend_from_slice(&0.75_f32.to_bits().to_be_bytes());
        block.extend_from_slice(&size.to_be_bytes());
        let mut custom_data = vec![CustomData::Block(block)];
        custom_data.extend(elements.iter().copied().map(CustomData::Value));
        self.add_object(
            "java.util.LinkedHashSet",
            vec![
                ClassValues {
                    name: "java.util.HashSet".into(),
                    fields: HashMap::new(),
                    custom_data,
                },
                ClassValues {
                    name: "java.util.LinkedHashSet".into(),
                    fields: HashMap::new(),
                    custom_data: vec![],
                },
            ],
        )
    }

    fn add_empty_set(&mut self) -> Result<NodeId, WireError> {
        // Match Collections.emptySet(), used by both empty emblem-card fields
        // in the stock MatchOptions constructor and NewTableDialog defaults.
        self.add_object(
            "java.util.Collections$EmptySet",
            vec![ClassValues {
                name: "java.util.Collections$EmptySet".into(),
                fields: HashMap::new(),
                custom_data: vec![],
            }],
        )
    }

    fn add_deck_card_info(&mut self, card: &DeckCardEntry) -> Result<NodeId, WireError> {
        let card_name = self.add_string(card.card_name.clone())?;
        let set_code = self.add_string(card.set_code.clone())?;
        let card_number = self.add_string(card.card_number.clone())?;
        self.add_object(
            "mage.cards.decks.DeckCardInfo",
            vec![ClassValues {
                name: "mage.cards.decks.DeckCardInfo".into(),
                fields: HashMap::from([
                    (
                        "amount".to_owned(),
                        FieldValue::Primitive(PrimitiveValue::Int(card.amount)),
                    ),
                    (
                        "cardName".to_owned(),
                        FieldValue::Reference(Some(card_name)),
                    ),
                    (
                        "setCode".to_owned(),
                        FieldValue::Reference(Some(set_code)),
                    ),
                    (
                        "cardNumber".to_owned(),
                        FieldValue::Reference(Some(card_number)),
                    ),
                ]),
                custom_data: vec![],
            }],
        )
    }

    /// Build the exact MageServer MatchOptions object from server-validated
    /// choices. Unsupported enum values fail at serialization time.
    pub fn add_match_options(
        &mut self,
        options: &MatchOptionsConfig,
    ) -> Result<NodeId, WireError> {
        let name = self.add_string(options.name.clone())?;
        // The stock constructor shares the empty name/password String instance.
        let password_value = options.password.as_deref().unwrap_or_default();
        let password = if options.name.is_empty() && password_value.is_empty() {
            name
        } else {
            self.add_string(password_value.to_owned())?
        };
        let game_type = self.add_string(options.game_type.clone())?;
        let deck_type = self.add_string(options.deck_type.clone())?;

        let mut player_types = Vec::with_capacity(options.player_types.len());
        for player_type in &options.player_types {
            player_types.push(self.add_enum("mage.players.PlayerType", player_type)?);
        }
        let player_types = self.add_array_list(&player_types)?;

        let banned_users = self.add_linked_hash_set(&[])?;
        // Collections.emptySet() is a shared singleton in the stock Java
        // client. Reuse its NodeId so ObjectOutputStream emits TC_REFERENCE
        // for both fields rather than serializing two distinct empty sets.
        let empty_emblem_cards = self.add_empty_set()?;
        let global_emblem_cards = empty_emblem_cards;
        let per_player_emblem_cards = empty_emblem_cards;
        let skill_level = self.add_enum("mage.constants.SkillLevel", &options.skill_level)?;
        let match_time_limit =
            self.add_enum("mage.constants.MatchTimeLimit", &options.match_time_limit)?;
        let match_buffer_time =
            self.add_enum("mage.constants.MatchBufferTime", &options.match_buffer_time)?;
        let mulligan_type =
            self.add_enum("mage.game.mulligan.MulliganType", &options.mulligan_type)?;
        // Stock NewTableDialog sets both values even when the game type
        // hides/disables those controls; Java defaults are not relied upon
        // during ObjectInputStream deserialization.
        let attack_option = Some(
            self.add_enum("mage.constants.MultiplayerAttackOption", "MULTIPLE")?,
        );
        let range = Some(self.add_enum("mage.constants.RangeOfInfluence", "ALL")?);

        let fields = HashMap::from([
            ("customStartHandSize".to_owned(), FieldValue::Primitive(PrimitiveValue::Int(7))),
            ("customStartHandSizeEnabled".to_owned(), FieldValue::Primitive(PrimitiveValue::Boolean(false))),
            ("customStartLife".to_owned(), FieldValue::Primitive(PrimitiveValue::Int(20))),
            ("customStartLifeEnabled".to_owned(), FieldValue::Primitive(PrimitiveValue::Boolean(false))),
            ("edhPowerLevel".to_owned(), FieldValue::Primitive(PrimitiveValue::Int(0))),
            ("freeMulligans".to_owned(), FieldValue::Primitive(PrimitiveValue::Int(0))),
            ("limited".to_owned(), FieldValue::Primitive(PrimitiveValue::Boolean(options.limited))),
            ("minimumRating".to_owned(), FieldValue::Primitive(PrimitiveValue::Int(0))),
            ("multiPlayer".to_owned(), FieldValue::Primitive(PrimitiveValue::Boolean(options.multi_player))),
            ("planeChase".to_owned(), FieldValue::Primitive(PrimitiveValue::Boolean(false))),
            ("quitRatio".to_owned(), FieldValue::Primitive(PrimitiveValue::Int(100))),
            ("rated".to_owned(), FieldValue::Primitive(PrimitiveValue::Boolean(options.rated))),
            ("rollbackTurnsAllowed".to_owned(), FieldValue::Primitive(PrimitiveValue::Boolean(true))),
            ("spectatorsAllowed".to_owned(), FieldValue::Primitive(PrimitiveValue::Boolean(options.spectators_allowed))),
            ("winsNeeded".to_owned(), FieldValue::Primitive(PrimitiveValue::Int(options.wins_needed.max(1)))),
            ("attackOption".to_owned(), FieldValue::Reference(attack_option)),
            ("bannedUsers".to_owned(), FieldValue::Reference(Some(banned_users))),
            ("deckType".to_owned(), FieldValue::Reference(Some(deck_type))),
            ("gameType".to_owned(), FieldValue::Reference(Some(game_type))),
            ("globalEmblemCards".to_owned(), FieldValue::Reference(Some(global_emblem_cards))),
            ("matchBufferTime".to_owned(), FieldValue::Reference(Some(match_buffer_time))),
            ("matchTimeLimit".to_owned(), FieldValue::Reference(Some(match_time_limit))),
            ("mulliganType".to_owned(), FieldValue::Reference(Some(mulligan_type))),
            ("name".to_owned(), FieldValue::Reference(Some(name))),
            ("password".to_owned(), FieldValue::Reference(Some(password))),
            ("perPlayerEmblemCards".to_owned(), FieldValue::Reference(Some(per_player_emblem_cards))),
            ("playerTypes".to_owned(), FieldValue::Reference(Some(player_types))),
            ("range".to_owned(), FieldValue::Reference(range)),
            ("skillLevel".to_owned(), FieldValue::Reference(Some(skill_level))),
        ]);
        self.add_object(
            "mage.game.match.MatchOptions",
            vec![ClassValues {
                name: "mage.game.match.MatchOptions".into(),
                fields,
                custom_data: vec![],
            }],
        )
    }

    pub fn add_tournament_options(
        &mut self,
        options: &TournamentOptionsConfig,
    ) -> Result<NodeId, WireError> {
        let limited_options = options
            .limited_options
            .as_ref()
            .map(|value| self.add_limited_options(value))
            .transpose()?;
        let match_options = self.add_match_options(&options.match_options)?;
        let name = self.add_string(&options.name)?;
        let password = options
            .password
            .as_deref()
            .map(|value| self.add_string(value))
            .transpose()?;
        let tournament_type = self.add_string(&options.tournament_type)?;
        let player_types = options
            .player_types
            .iter()
            .map(|value| self.add_enum("mage.players.PlayerType", value))
            .collect::<Result<Vec<_>, _>>()?;
        let player_types = self.add_array_list(&player_types)?;

        self.add_object(
            "mage.game.tournament.TournamentOptions",
            vec![ClassValues {
                name: "mage.game.tournament.TournamentOptions".into(),
                fields: HashMap::from([
                    ("minimumRating".to_owned(), FieldValue::Primitive(PrimitiveValue::Int(options.minimum_rating))),
                    ("numberRounds".to_owned(), FieldValue::Primitive(PrimitiveValue::Int(options.number_rounds))),
                    ("planeChase".to_owned(), FieldValue::Primitive(PrimitiveValue::Boolean(options.plane_chase))),
                    ("quitRatio".to_owned(), FieldValue::Primitive(PrimitiveValue::Int(options.quit_ratio))),
                    ("watchingAllowed".to_owned(), FieldValue::Primitive(PrimitiveValue::Boolean(options.watching_allowed))),
                    ("limitedOptions".to_owned(), FieldValue::Reference(limited_options)),
                    ("matchOptions".to_owned(), FieldValue::Reference(Some(match_options))),
                    ("name".to_owned(), FieldValue::Reference(Some(name))),
                    ("password".to_owned(), FieldValue::Reference(password)),
                    ("playerTypes".to_owned(), FieldValue::Reference(Some(player_types))),
                    ("tournamentType".to_owned(), FieldValue::Reference(Some(tournament_type))),
                ]),
                custom_data: vec![],
            }],
        )
    }

    fn add_limited_options(
        &mut self,
        options: &LimitedOptionsConfig,
    ) -> Result<NodeId, WireError> {
        let draft_cube_name = options
            .draft_cube_name
            .as_deref()
            .map(|value| self.add_string(value))
            .transpose()?;
        let jumpstart_packs = options
            .jumpstart_packs
            .as_deref()
            .map(|value| self.add_string(value))
            .transpose()?;
        let sets = options
            .sets
            .iter()
            .map(|value| self.add_string(value))
            .collect::<Result<Vec<_>, _>>()?;
        let sets = self.add_array_list(&sets)?;
        self.add_object(
            "mage.game.tournament.LimitedOptions",
            vec![ClassValues {
                name: "mage.game.tournament.LimitedOptions".into(),
                fields: HashMap::from([
                    ("constructionTime".to_owned(), FieldValue::Primitive(PrimitiveValue::Int(options.construction_time))),
                    ("isJumpstart".to_owned(), FieldValue::Primitive(PrimitiveValue::Boolean(options.is_jumpstart))),
                    ("isRandom".to_owned(), FieldValue::Primitive(PrimitiveValue::Boolean(options.is_random))),
                    ("isReshuffled".to_owned(), FieldValue::Primitive(PrimitiveValue::Boolean(options.is_reshuffled))),
                    ("isRichMan".to_owned(), FieldValue::Primitive(PrimitiveValue::Boolean(options.is_rich_man))),
                    ("numberBoosters".to_owned(), FieldValue::Primitive(PrimitiveValue::Int(options.number_boosters))),
                    ("cubeFromDeck".to_owned(), FieldValue::Reference(None)),
                    ("draftCube".to_owned(), FieldValue::Reference(None)),
                    ("draftCubeName".to_owned(), FieldValue::Reference(draft_cube_name)),
                    ("jumpstartPacks".to_owned(), FieldValue::Reference(jumpstart_packs)),
                    ("sets".to_owned(), FieldValue::Reference(Some(sets))),
                ]),
                custom_data: vec![],
            }],
        )
    }

    /// Build a DeckCardLists value from selected main-deck and sideboard cards.
    /// The unavailable DeckCardLayout helper remains null, matching the server's
    /// optional object field; card records and their container types are exact.
    pub fn add_deck_card_lists(
        &mut self,
        name: &str,
        author: &str,
        cards: &[DeckCardEntry],
        sideboard: &[DeckCardEntry],
    ) -> Result<NodeId, WireError> {
        let name = self.add_string(name)?;
        let author = self.add_string(author)?;
        let mut card_nodes = Vec::with_capacity(cards.len());
        for card in cards {
            card_nodes.push(self.add_deck_card_info(card)?);
        }
        let mut sideboard_nodes = Vec::with_capacity(sideboard.len());
        for card in sideboard {
            sideboard_nodes.push(self.add_deck_card_info(card)?);
        }
        let cards = self.add_array_list(&card_nodes)?;
        let sideboard = self.add_array_list(&sideboard_nodes)?;
        self.add_object(
            "mage.cards.decks.DeckCardLists",
            vec![ClassValues {
                name: "mage.cards.decks.DeckCardLists".into(),
                fields: HashMap::from([
                    ("author".to_owned(), FieldValue::Reference(Some(author))),
                    ("cardLayout".to_owned(), FieldValue::Reference(None)),
                    ("cards".to_owned(), FieldValue::Reference(Some(cards))),
                    ("name".to_owned(), FieldValue::Reference(Some(name))),
                    ("sideboard".to_owned(), FieldValue::Reference(Some(sideboard))),
                    ("sideboardLayout".to_owned(), FieldValue::Reference(None)),
                ]),
                custom_data: vec![],
            }],
        )
    }

    pub fn add_mage_version(
        &mut self,
        major: i32,
        minor: i32,
        release: i32,
        build_time: &str,
        release_info: &str,
    ) -> Result<NodeId, WireError> {
        let build_time = self.add_string(build_time)?;
        let release_info = self.add_string(release_info)?;
        let fields = HashMap::from([
            (
                "major".to_owned(),
                FieldValue::Primitive(PrimitiveValue::Int(major)),
            ),
            (
                "minor".to_owned(),
                FieldValue::Primitive(PrimitiveValue::Int(minor)),
            ),
            (
                "release".to_owned(),
                FieldValue::Primitive(PrimitiveValue::Int(release)),
            ),
            (
                "buildTime".to_owned(),
                FieldValue::Reference(Some(build_time)),
            ),
            (
                "releaseInfo".to_owned(),
                FieldValue::Reference(Some(release_info)),
            ),
        ]);
        self.add_object(
            "mage.utils.MageVersion",
            vec![ClassValues {
                name: "mage.utils.MageVersion".into(),
                fields,
                custom_data: vec![],
            }],
        )
    }

    fn add_skip_priority_steps(
        &mut self,
        settings: &SkipPriorityStepsSettings,
    ) -> Result<NodeId, WireError> {
        let fields = HashMap::from([
            (
                "upkeep".to_owned(),
                FieldValue::Primitive(PrimitiveValue::Boolean(settings.upkeep)),
            ),
            (
                "draw".to_owned(),
                FieldValue::Primitive(PrimitiveValue::Boolean(settings.draw)),
            ),
            (
                "main1".to_owned(),
                FieldValue::Primitive(PrimitiveValue::Boolean(settings.main1)),
            ),
            (
                "beforeCombat".to_owned(),
                FieldValue::Primitive(PrimitiveValue::Boolean(settings.before_combat)),
            ),
            (
                "endOfCombat".to_owned(),
                FieldValue::Primitive(PrimitiveValue::Boolean(settings.end_of_combat)),
            ),
            (
                "main2".to_owned(),
                FieldValue::Primitive(PrimitiveValue::Boolean(settings.main2)),
            ),
            (
                "endOfTurn".to_owned(),
                FieldValue::Primitive(PrimitiveValue::Boolean(settings.end_of_turn)),
            ),
        ]);
        self.add_object(
            "mage.players.net.SkipPrioritySteps",
            vec![ClassValues {
                name: "mage.players.net.SkipPrioritySteps".into(),
                fields,
                custom_data: vec![],
            }],
        )
    }

    fn add_user_skip_priority_steps(
        &mut self,
        settings: &UserSkipPriorityStepsSettings,
    ) -> Result<NodeId, WireError> {
        let opponent_turn = self.add_skip_priority_steps(&settings.opponent_turn)?;
        let your_turn = self.add_skip_priority_steps(&settings.your_turn)?;
        let fields = HashMap::from([
            (
                "stopOnDeclareAttackers".to_owned(),
                FieldValue::Primitive(PrimitiveValue::Boolean(settings.stop_on_declare_attackers)),
            ),
            (
                "stopOnDeclareBlockersWithZeroPermanents".to_owned(),
                FieldValue::Primitive(PrimitiveValue::Boolean(
                    settings.stop_on_declare_blockers_with_zero_permanents,
                )),
            ),
            (
                "stopOnDeclareBlockersWithAnyPermanents".to_owned(),
                FieldValue::Primitive(PrimitiveValue::Boolean(
                    settings.stop_on_declare_blockers_with_any_permanents,
                )),
            ),
            (
                "stopOnAllMainPhases".to_owned(),
                FieldValue::Primitive(PrimitiveValue::Boolean(settings.stop_on_all_main_phases)),
            ),
            (
                "stopOnAllEndPhases".to_owned(),
                FieldValue::Primitive(PrimitiveValue::Boolean(settings.stop_on_all_end_phases)),
            ),
            (
                "stopOnStackNewObjects".to_owned(),
                FieldValue::Primitive(PrimitiveValue::Boolean(settings.stop_on_stack_new_objects)),
            ),
            (
                "opponentTurn".to_owned(),
                FieldValue::Reference(Some(opponent_turn)),
            ),
            (
                "yourTurn".to_owned(),
                FieldValue::Reference(Some(your_turn)),
            ),
        ]);
        self.add_object(
            "mage.players.net.UserSkipPrioritySteps",
            vec![ClassValues {
                name: "mage.players.net.UserSkipPrioritySteps".into(),
                fields,
                custom_data: vec![],
            }],
        )
    }

    /// Add a UserData object using the exact pinned schema descriptors and
    /// constructor defaults used by the stock client. No SUIDs or field order
    /// are copied into this builder by hand.
    pub fn add_user_data(&mut self, settings: &MageUserData) -> Result<NodeId, WireError> {
        let user_skip_priority_steps =
            self.add_user_skip_priority_steps(&settings.user_skip_priority_steps)?;
        let flag_name = self.add_string(settings.flag_name.clone())?;
        let empty_match_history = self.add_string(String::new())?;
        let empty_tourney_history = self.add_string(String::new())?;
        let user_id_str = self.add_string(settings.user_id_str.clone())?;
        let requested_hand_players_list = self.add_hash_map(&[])?;

        let fields = HashMap::from([
            (
                "allowRequestShowHandCards".to_owned(),
                FieldValue::Primitive(PrimitiveValue::Boolean(
                    settings.allow_request_show_hand_cards,
                )),
            ),
            (
                "askMoveToGraveOrder".to_owned(),
                FieldValue::Primitive(PrimitiveValue::Boolean(settings.ask_move_to_grave_order)),
            ),
            (
                "autoOrderTrigger".to_owned(),
                FieldValue::Primitive(PrimitiveValue::Boolean(settings.auto_order_trigger)),
            ),
            (
                "autoTargetLevel".to_owned(),
                FieldValue::Primitive(PrimitiveValue::Int(settings.auto_target_level)),
            ),
            (
                "avatarId".to_owned(),
                FieldValue::Primitive(PrimitiveValue::Int(settings.avatar_id)),
            ),
            (
                "confirmEmptyManaPool".to_owned(),
                FieldValue::Primitive(PrimitiveValue::Boolean(settings.confirm_empty_mana_pool)),
            ),
            (
                "constructedRating".to_owned(),
                FieldValue::Primitive(PrimitiveValue::Int(0)),
            ),
            (
                "generalRating".to_owned(),
                FieldValue::Primitive(PrimitiveValue::Int(0)),
            ),
            (
                "groupId".to_owned(),
                FieldValue::Primitive(PrimitiveValue::Int(2)),
            ),
            (
                "limitedRating".to_owned(),
                FieldValue::Primitive(PrimitiveValue::Int(0)),
            ),
            (
                "manaPoolAutomatic".to_owned(),
                FieldValue::Primitive(PrimitiveValue::Boolean(settings.mana_pool_automatic)),
            ),
            (
                "manaPoolAutomaticRestricted".to_owned(),
                FieldValue::Primitive(PrimitiveValue::Boolean(
                    settings.mana_pool_automatic_restricted,
                )),
            ),
            (
                "matchQuitRatio".to_owned(),
                FieldValue::Primitive(PrimitiveValue::Int(0)),
            ),
            (
                "passPriorityActivation".to_owned(),
                FieldValue::Primitive(PrimitiveValue::Boolean(settings.pass_priority_activation)),
            ),
            (
                "passPriorityCast".to_owned(),
                FieldValue::Primitive(PrimitiveValue::Boolean(settings.pass_priority_cast)),
            ),
            (
                "tourneyQuitRatio".to_owned(),
                FieldValue::Primitive(PrimitiveValue::Int(0)),
            ),
            (
                "useFirstManaAbility".to_owned(),
                FieldValue::Primitive(PrimitiveValue::Boolean(settings.use_first_mana_ability)),
            ),
            (
                "useSameSettingsForReplacementEffects".to_owned(),
                FieldValue::Primitive(PrimitiveValue::Boolean(
                    settings.use_same_settings_for_replacement_effects,
                )),
            ),
            (
                "flagName".to_owned(),
                FieldValue::Reference(Some(flag_name)),
            ),
            (
                "matchHistory".to_owned(),
                FieldValue::Reference(Some(empty_match_history)),
            ),
            (
                "requestedHandPlayersList".to_owned(),
                FieldValue::Reference(Some(requested_hand_players_list)),
            ),
            (
                "tourneyHistory".to_owned(),
                FieldValue::Reference(Some(empty_tourney_history)),
            ),
            (
                "userIdStr".to_owned(),
                FieldValue::Reference(Some(user_id_str)),
            ),
            (
                "userSkipPrioritySteps".to_owned(),
                FieldValue::Reference(Some(user_skip_priority_steps)),
            ),
        ]);
        self.add_object(
            "mage.players.net.UserData",
            vec![ClassValues {
                name: "mage.players.net.UserData".into(),
                fields,
                custom_data: vec![],
            }],
        )
    }

    /// Add a Java enum constant after validating both the enum class and
    /// constant against the pinned XMage schema.
    pub fn add_enum(&mut self, class_name: &str, constant: &str) -> Result<NodeId, WireError> {
        let schema = xmage_protocol::generated::JAVA_CLASSES
            .iter()
            .find(|class| class.name == class_name)
            .ok_or_else(|| WireError::UnknownClass(class_name.to_owned()))?;
        if !schema.is_enum || !schema.enum_constants.contains(&constant) {
            return Err(WireError::InvalidEnumConstant {
                class: class_name.to_owned(),
                constant: constant.to_owned(),
            });
        }
        // Java enum constants are singleton instances. Reuse one graph node
        // so repeated values are encoded as TC_REFERENCE, like ObjectOutputStream.
        let key = (class_name.to_owned(), constant.to_owned());
        if let Some(node) = self.enum_ids.get(&key) {
            return Ok(*node);
        }

        let class = self.ensure_class(class_name)?;
        let node = self.graph.reserve_node()?;
        self.graph.define_node(
            node,
            ValueNode::Enum {
                class,
                constant: JavaString::from(constant.to_owned()),
            },
        )?;
        self.enum_ids.insert(key, node);
        Ok(node)
    }

    pub fn add_uuid(&mut self, value: u128) -> Result<NodeId, WireError> {
        let fields = HashMap::from([
            (
                "leastSigBits".to_owned(),
                FieldValue::Primitive(PrimitiveValue::Long(value as u64 as i64)),
            ),
            (
                "mostSigBits".to_owned(),
                FieldValue::Primitive(PrimitiveValue::Long((value >> 64) as u64 as i64)),
            ),
        ]);
        self.add_object(
            "java.util.UUID",
            vec![ClassValues {
                name: "java.util.UUID".into(),
                fields,
                custom_data: vec![],
            }],
        )
    }

    fn add_rpc_argument(
        &mut self,
        signature: &str,
        argument: &RpcArgument,
        index: usize,
    ) -> Result<Option<NodeId>, WireError> {
        if !self.argument_matches_java_type(argument, signature) {
            return Err(WireError::ArgumentTypeMismatch {
                index,
                expected: signature.to_owned(),
                actual: argument.kind(),
            });
        }
        if matches!(argument, RpcArgument::Null) {
            return Ok(None);
        }

        match argument {
            RpcArgument::Null => Ok(None),
            RpcArgument::String(value) => self.add_string(value.clone()).map(Some),
            RpcArgument::Boolean(value) => self.add_boolean(*value).map(Some),
            RpcArgument::Integer(value) => self.add_integer(*value).map(Some),
            RpcArgument::Long(value) => self.add_long(*value).map(Some),
            RpcArgument::Uuid(value) => self.add_uuid(*value).map(Some),
            RpcArgument::Enum {
                class_name,
                constant,
            } => self.add_enum(class_name, constant).map(Some),
            RpcArgument::UuidSet(values) => self.add_uuid_set(values).map(Some),
            RpcArgument::MageVersion { major, minor, release, build_time, release_info } => self
                .add_mage_version(*major, *minor, *release, build_time, release_info)
                .map(Some),
            RpcArgument::DeckCardLists { name, author, cards, sideboard } => self
                .add_deck_card_lists(name, author, cards, sideboard)
                .map(Some),
            RpcArgument::UserData(settings) => self.add_user_data(settings).map(Some),
            RpcArgument::MatchOptions(options) => self.add_match_options(options).map(Some),
            RpcArgument::TournamentOptions(options) => self.add_tournament_options(options).map(Some),
            RpcArgument::Existing(value) => Ok(Some(*value)),
        }
    }

    fn add_reference_array(
        &mut self,
        class_name: &str,
        elements: Vec<Option<NodeId>>,
    ) -> Result<NodeId, WireError> {
        let class = self.ensure_class(class_name)?;
        let node = self.graph.reserve_node()?;
        self.graph.define_node(
            node,
            ValueNode::Array {
                class,
                elements: ArrayElements::References(elements),
            },
        )?;
        Ok(node)
    }

    fn add_string_array(&mut self, values: &[String]) -> Result<NodeId, WireError> {
        let mut elements = Vec::with_capacity(values.len());
        for value in values {
            elements.push(Some(self.add_string(value.clone())?));
        }
        self.add_reference_array(STRING_ARRAY, elements)
    }

    fn add_hash_map(&mut self, entries: &[(String, String)]) -> Result<NodeId, WireError> {
        let mut values = Vec::with_capacity(entries.len());
        for (key, value) in entries {
            values.push((key.clone(), self.add_string(value.clone())?));
        }
        self.add_hash_map_nodes(&values)
    }

    /// Add a Java HashMap whose values are already-built object nodes. Java's
    /// HashMap.writeObject iterates buckets rather than caller insertion order,
    /// so keys are sorted with the same UTF-16 hash/bucket rule as add_hash_map.
    fn add_hash_map_nodes(&mut self, entries: &[(String, NodeId)]) -> Result<NodeId, WireError> {
        let capacity = if entries.is_empty() {
            16usize
        } else {
            entries
                .len()
                .saturating_mul(4)
                .div_ceil(3)
                .max(16)
                .checked_next_power_of_two()
                .unwrap_or(usize::MAX)
        };
        let capacity_i32 = i32::try_from(capacity).unwrap_or(i32::MAX);
        let threshold = if entries.is_empty() {
            0
        } else {
            ((capacity_i32 as f32) * 0.75) as i32
        };

        let mut block = Vec::with_capacity(8);
        block.extend_from_slice(&capacity_i32.to_be_bytes());
        block.extend_from_slice(&(i32::try_from(entries.len()).unwrap_or(i32::MAX)).to_be_bytes());
        let mut custom_data = vec![CustomData::Block(block)];

        let mut ordered: Vec<_> = entries.iter().enumerate().collect();
        ordered.sort_by_key(|(ordinal, (key, _))| (java_string_bucket(key, capacity), *ordinal));
        for (_, (key, value)) in ordered {
            custom_data.push(CustomData::Value(self.add_string(key.clone())?));
            custom_data.push(CustomData::Value(*value));
        }

        let fields = HashMap::from([
            (
                "loadFactor".to_owned(),
                FieldValue::Primitive(PrimitiveValue::Float(0.75)),
            ),
            (
                "threshold".to_owned(),
                FieldValue::Primitive(PrimitiveValue::Int(threshold)),
            ),
        ]);
        self.add_object(
            HASH_MAP,
            vec![ClassValues {
                name: HASH_MAP.into(),
                fields,
                custom_data,
            }],
        )
    }

    fn add_client_holder(
        &mut self,
        callback_session_id: &str,
        lease_period_ms: i64,
        callback_config: &[(String, String)],
    ) -> Result<NodeId, WireError> {
        let config = self.add_hash_map(callback_config)?;
        let callback_session = self.add_string(callback_session_id)?;
        let holder_fields = HashMap::from([
            (
                "leasePeriod".to_owned(),
                FieldValue::Primitive(PrimitiveValue::Long(lease_period_ms)),
            ),
            ("config".to_owned(), FieldValue::Reference(Some(config))),
            (
                "sessionId".to_owned(),
                FieldValue::Reference(Some(callback_session)),
            ),
        ]);
        self.add_object(
            CLIENT_HOLDER,
            vec![ClassValues {
                name: CLIENT_HOLDER.into(),
                fields: holder_fields,
                custom_data: vec![],
            }],
        )
    }

    /// Build the periodic JBoss lease renewal request. This is distinct from
    /// the initial $PING$ bootstrap: renewal includes ClientHolderKey[CSID]
    /// and leaves InvocationRequest.returnPayload null, matching JBoss 2.5.4.SP5.
    pub fn build_lease_ping_request(
        mut self,
        lease_session_id: &str,
        lease_pinger_id: &str,
        timestamp_ms: u128,
        callback_session_id: &str,
        lease_period_ms: i64,
        callback_config: &[(String, String)],
    ) -> Result<RemotingMessage, WireError> {
        let holder =
            self.add_client_holder(callback_session_id, lease_period_ms, callback_config)?;

        let holders = self.add_hash_map_nodes(&[(callback_session_id.to_owned(), holder)])?;
        let pinger = self.add_string(lease_pinger_id)?;
        let timestamp = self.add_string(timestamp_ms.to_string())?;
        let request_payload = self.add_hash_map_nodes(&[
            ("leasePingerId".to_owned(), pinger),
            ("timeStamp".to_owned(), timestamp),
            ("ClientHolderKey".to_owned(), holders),
        ])?;
        let argument = self.add_string("$PING$")?;

        self.finish_invocation_request(
            Some(argument),
            Some(lease_session_id),
            None,
            Some(request_payload),
            None,
            None,
        )
    }

    /// First half of orderly JBoss lease shutdown: detach one callback session
    /// by passing its ClientHolder directly under ClientHolderKey.
    pub fn build_callback_holder_disconnect_request(
        mut self,
        lease_session_id: &str,
        callback_session_id: &str,
        lease_period_ms: i64,
        callback_config: &[(String, String)],
    ) -> Result<RemotingMessage, WireError> {
        let holder =
            self.add_client_holder(callback_session_id, lease_period_ms, callback_config)?;
        let timeout = self.add_string("30000")?;
        let request_payload = self.add_hash_map_nodes(&[
            ("ClientHolderKey".to_owned(), holder),
            ("timeout".to_owned(), timeout),
        ])?;
        let argument = self.add_string("$DISCONNECT$")?;
        self.finish_invocation_request(
            Some(argument),
            Some(lease_session_id),
            None,
            Some(request_payload),
            None,
            None,
        )
    }

    /// Final half of orderly JBoss lease shutdown: disconnect the invoker
    /// lease after its callback ClientHolder has been detached.
    pub fn build_lease_disconnect_request(
        mut self,
        lease_session_id: &str,
    ) -> Result<RemotingMessage, WireError> {
        let timeout = self.add_string("30000")?;
        let request_payload = self.add_hash_map_nodes(&[("timeout".to_owned(), timeout)])?;
        let argument = self.add_string("$DISCONNECT$")?;
        self.finish_invocation_request(
            Some(argument),
            Some(lease_session_id),
            None,
            Some(request_payload),
            None,
            None,
        )
    }

    fn add_name_based_invocation(
        &mut self,
        method_name: &str,
        parameters: &[RpcArgument],
        signature: &[String],
    ) -> Result<NodeId, WireError> {
        if parameters.len() != signature.len() {
            return Err(WireError::InvalidArgumentCount {
                expected: signature.len(),
                actual: parameters.len(),
            });
        }

        let method = self.add_string(method_name)?;
        let mut params = Vec::with_capacity(parameters.len());
        for (index, (argument, signature)) in parameters.iter().zip(signature).enumerate() {
            params.push(self.add_rpc_argument(signature, argument, index)?);
        }
        // The stock JBoss NameBasedInvocation constructor stores null when
        // the parameter array is empty; preserve that distinction on the wire.
        let parameter_array = if params.is_empty() {
            None
        } else {
            Some(self.add_reference_array(OBJECT_ARRAY, params)?)
        };
        let signature_array = self.add_string_array(signature)?;

        let remote_fields = HashMap::from([
            ("methodName".to_owned(), FieldValue::Reference(Some(method))),
            ("params".to_owned(), FieldValue::Reference(parameter_array)),
        ]);
        let name_fields = HashMap::from([(
            "sig".to_owned(),
            FieldValue::Reference(Some(signature_array)),
        )]);

        self.add_object(
            NAME_BASED_INVOCATION,
            vec![
                ClassValues {
                    name: REMOTE_INVOCATION.into(),
                    fields: remote_fields,
                    custom_data: vec![],
                },
                ClassValues {
                    name: NAME_BASED_INVOCATION.into(),
                    fields: name_fields,
                    custom_data: vec![],
                },
            ],
        )
    }

    /// Resolve the Java parameter types from the checked-in MageServer schema
    /// and build the invocation. An overloaded method that is still ambiguous
    /// for these argument values must use build_mage_server_call with an
    /// explicitly selected signature.
    pub fn build_mage_server_call_from_catalog(
        self,
        method_name: &str,
        parameters: &[RpcArgument],
        session_id: &str,
        request_metadata: &[(String, String)],
    ) -> Result<RemotingMessage, WireError> {
        // Resolve overloads in one pass without allocating candidate,
        // same-arity, and compatible Vecs on every RPC. The generated catalog
        // is small and immutable, so borrowed references are sufficient.
        let mut first_candidate = None;
        let mut first_same_arity = None;
        let mut selected = None;
        let mut selected_count = 0usize;

        for method in xmage_protocol::generated::MAGE_SERVER_METHODS
            .iter()
            .filter(|method| method.name == method_name)
        {
            first_candidate.get_or_insert(method);
            if method.params.len() != parameters.len() {
                continue;
            }
            first_same_arity.get_or_insert(method);
            if parameters
                .iter()
                .zip(method.params)
                .all(|(argument, parameter)| self.argument_matches_java_type(argument, parameter.java_type))
            {
                selected = Some(method);
                selected_count += 1;
            }
        }

        let Some(first_candidate) = first_candidate else {
            return Err(WireError::UnknownServerMethod(method_name.to_owned()));
        };
        if first_same_arity.is_none() {
            return Err(WireError::InvalidArgumentCount {
                expected: first_candidate.params.len(),
                actual: parameters.len(),
            });
        }

        if selected_count == 0 {
            let method = first_same_arity.expect("same-arity method was recorded");
            if let Some((index, (argument, parameter))) =
                parameters.iter().zip(method.params).enumerate().find(
                    |(_, (argument, parameter))| {
                        !self.argument_matches_java_type(argument, parameter.java_type)
                    },
                )
            {
                return Err(WireError::ArgumentTypeMismatch {
                    index,
                    expected: parameter.java_type.to_owned(),
                    actual: argument.kind(),
                });
            }
        }

        if selected_count > 1 {
            return Err(WireError::AmbiguousServerMethod {
                method: method_name.to_owned(),
                matches: selected_count,
            });
        }

        let selected = selected.expect("one compatible overload was selected");
        let signature: Vec<String> = selected
            .params
            .iter()
            .map(|parameter| parameter.java_type.to_owned())
            .collect();

        self.build_mage_server_call(
            method_name,
            parameters,
            &signature,
            session_id,
            request_metadata,
        )
    }

    fn add_internal_invocation(
        &mut self,
        method_name: &str,
        parameters: &[RpcArgument],
    ) -> Result<NodeId, WireError> {
        let method = self.add_string(method_name)?;
        let mut parameter_nodes = Vec::with_capacity(parameters.len());
        for (index, argument) in parameters.iter().enumerate() {
            let signature = match argument {
                RpcArgument::Null => "java.lang.Object",
                RpcArgument::String(_) => "java.lang.String",
                RpcArgument::Boolean(_) => "java.lang.Boolean",
                RpcArgument::Integer(_) => "java.lang.Integer",
                RpcArgument::Long(_) => "java.lang.Long",
                RpcArgument::Uuid(_) => "java.util.UUID",
                RpcArgument::UuidSet(_) => "java.util.Set",
                RpcArgument::MageVersion { .. } => "mage.utils.MageVersion",
                RpcArgument::DeckCardLists { .. } => "mage.cards.decks.DeckCardLists",
                RpcArgument::UserData(_) => "mage.players.net.UserData",
                RpcArgument::MatchOptions(_) => "mage.game.match.MatchOptions",
                RpcArgument::TournamentOptions(_) => "mage.game.tournament.TournamentOptions",
                RpcArgument::Enum { class_name, .. } => class_name.as_str(),
                RpcArgument::Existing(_) => "java.lang.Object",
            };
            parameter_nodes.push(self.add_rpc_argument(signature, argument, index)?);
        }
        let parameter_array = if parameter_nodes.is_empty() {
            None
        } else {
            Some(self.add_reference_array(OBJECT_ARRAY, parameter_nodes)?)
        };

        let fields = HashMap::from([
            ("methodName".to_owned(), FieldValue::Reference(Some(method))),
            ("params".to_owned(), FieldValue::Reference(parameter_array)),
        ]);
        self.add_object(
            "org.jboss.remoting.invocation.InternalInvocation",
            vec![ClassValues {
                name: REMOTE_INVOCATION.into(),
                fields,
                custom_data: vec![],
            }],
        )
    }

    /// Build an internal JBoss Remoting InvocationRequest, such as
    /// getSecondaryInvokerLocator or addListener. These are not MageServer RPCs.
    pub fn build_internal_invocation_request(
        mut self,
        method_name: &str,
        parameters: &[RpcArgument],
        session_id: Option<&str>,
        subsystem: Option<&str>,
        request_metadata: &[(String, String)],
    ) -> Result<RemotingMessage, WireError> {
        let argument = self.add_internal_invocation(method_name, parameters)?;
        let request_payload = if request_metadata.is_empty() {
            None
        } else {
            Some(self.add_hash_map(request_metadata)?)
        };
        self.finish_invocation_request(
            Some(argument),
            session_id,
            subsystem,
            request_payload,
            None,
            None,
        )
    }

    /// Build the stock addListener request for a Bisocket callback endpoint.
    /// The caller supplies a callback endpoint that is already listening (or is
    /// managed by a higher-level callback server).
    pub fn build_add_listener_request(
        mut self,
        listener_id: &str,
        callback_host: &str,
        callback_port: u16,
        callback_session_id: &str,
    ) -> Result<RemotingMessage, WireError> {
        let port_string = callback_port.to_string();
        let locator_parameters = vec![
            ("callbackServerHost".to_owned(), callback_host.to_owned()),
            ("callbackServerPort".to_owned(), port_string.clone()),
            ("callbackServerProtocol".to_owned(), "bisocket".to_owned()),
            ("isCallbackServer".to_owned(), "true".to_owned()),
        ];
        let locator = self.add_invoker_locator(
            "bisocket",
            callback_host,
            i32::from(callback_port),
            "callback",
            &locator_parameters,
        )?;
        let argument = self.add_internal_invocation("addListener", &[])?;
        // JBoss Client.addListener places only listenerId and the callback
        // metadata in InvocationRequest.requestPayload. The callback server
        // locator carries callbackServerHost/Port/Protocol separately.
        let request_metadata = vec![
            ("listenerId".to_owned(), listener_id.to_owned()),
            ("isCallbackServer".to_owned(), "true".to_owned()),
        ];
        let request_payload = Some(self.add_hash_map(&request_metadata)?);
        self.finish_invocation_request(
            Some(argument),
            Some(callback_session_id),
            Some(crate::CALLBACK_SUBSYSTEM),
            request_payload,
            None,
            Some(locator),
        )
    }

    /// The second CALLBACK-subsystem request in the JBoss addListener sequence
    /// has no arg, no locator and empty request metadata; it asks JBoss to start
    /// the callback object stream after listener registration.
    pub fn build_callback_stream_open_request(
        self,
        callback_session_id: &str,
    ) -> Result<RemotingMessage, WireError> {
        self.finish_invocation_request(
            None,
            Some(callback_session_id),
            Some(crate::CALLBACK_SUBSYSTEM),
            None,
            None,
            None,
        )
    }

    /// Build a JBoss invocation request whose arg is a direct Java String, for
    /// control calls such as $PING$ and $DISCONNECT$.
    pub fn build_string_argument_request(
        mut self,
        argument: &str,
        session_id: Option<&str>,
        subsystem: Option<&str>,
        request_metadata: &[(String, String)],
    ) -> Result<RemotingMessage, WireError> {
        let argument = self.add_string(argument)?;
        let request_payload = Some(self.add_hash_map(request_metadata)?);
        let return_payload = Some(self.add_hash_map(&[])?);
        self.finish_invocation_request(
            Some(argument),
            session_id,
            subsystem,
            request_payload,
            return_payload,
            None,
        )
    }

    fn finish_invocation_request(
        mut self,
        argument: Option<NodeId>,
        session_id: Option<&str>,
        subsystem: Option<&str>,
        request_payload: Option<NodeId>,
        return_payload: Option<NodeId>,
        locator: Option<NodeId>,
    ) -> Result<RemotingMessage, WireError> {
        let session_node = match session_id {
            Some(value) => Some(self.add_string(value)?),
            None => None,
        };
        let subsystem_node = match subsystem {
            Some(value) => Some(self.add_string(value)?),
            None => None,
        };
        let fields = HashMap::from([
            ("arg".to_owned(), FieldValue::Reference(argument)),
            ("locator".to_owned(), FieldValue::Reference(locator)),
            (
                "requestPayload".to_owned(),
                FieldValue::Reference(request_payload),
            ),
            (
                "returnPayload".to_owned(),
                FieldValue::Reference(return_payload),
            ),
            ("sessionId".to_owned(), FieldValue::Reference(session_node)),
            (
                "subsystem".to_owned(),
                FieldValue::Reference(subsystem_node),
            ),
        ]);
        let root = self.add_object(
            INVOCATION_REQUEST,
            vec![ClassValues {
                name: INVOCATION_REQUEST.into(),
                fields,
                custom_data: vec![],
            }],
        )?;
        self.graph.add_root(root)?;
        Ok(RemotingMessage {
            graph: self.graph.finish()?,
            root,
        })
    }

    /// Build a MageServer InvocationRequest. request_metadata normally includes
    /// writeTimeout=10000 and generalizeSocketException=true.
    pub fn build_mage_server_call(
        mut self,
        method_name: &str,
        parameters: &[RpcArgument],
        signature: &[String],
        session_id: &str,
        request_metadata: &[(String, String)],
    ) -> Result<RemotingMessage, WireError> {
        let invocation = self.add_name_based_invocation(method_name, parameters, signature)?;
        let request_payload = Some(self.add_hash_map(request_metadata)?);
        let session = self.add_string(session_id)?;
        let subsystem = self.add_string(crate::MAGE_SUBSYSTEM)?;

        let fields = HashMap::from([
            ("arg".to_owned(), FieldValue::Reference(Some(invocation))),
            ("locator".to_owned(), FieldValue::Reference(None)),
            (
                "requestPayload".to_owned(),
                FieldValue::Reference(request_payload),
            ),
            ("returnPayload".to_owned(), FieldValue::Reference(None)),
            ("sessionId".to_owned(), FieldValue::Reference(Some(session))),
            (
                "subsystem".to_owned(),
                FieldValue::Reference(Some(subsystem)),
            ),
        ]);
        let root = self.add_object(
            INVOCATION_REQUEST,
            vec![ClassValues {
                name: INVOCATION_REQUEST.into(),
                fields,
                custom_data: vec![],
            }],
        )?;
        self.graph.add_root(root)?;
        Ok(RemotingMessage {
            graph: self.graph.finish()?,
            root,
        })
    }

    /// Build an InvocationResponse around an existing result and payload node.
    pub fn build_response(
        mut self,
        session_id: Option<&str>,
        is_exception: bool,
        result: Option<NodeId>,
        payload: Option<NodeId>,
    ) -> Result<RemotingMessage, WireError> {
        let session = match session_id {
            Some(value) => Some(self.add_string(value)?),
            None => None,
        };
        let fields = HashMap::from([
            (
                "isException".to_owned(),
                FieldValue::Primitive(PrimitiveValue::Boolean(is_exception)),
            ),
            ("payload".to_owned(), FieldValue::Reference(payload)),
            ("result".to_owned(), FieldValue::Reference(result)),
            ("sessionId".to_owned(), FieldValue::Reference(session)),
        ]);
        let root = self.add_object(
            INVOCATION_RESPONSE,
            vec![ClassValues {
                name: INVOCATION_RESPONSE.into(),
                fields,
                custom_data: vec![],
            }],
        )?;
        self.graph.add_root(root)?;
        Ok(RemotingMessage {
            graph: self.graph.finish()?,
            root,
        })
    }

    fn add_object(
        &mut self,
        leaf_class: &str,
        values: Vec<ClassValues>,
    ) -> Result<NodeId, WireError> {
        let leaf_id = self.ensure_class(leaf_class)?;
        let mut chain = Vec::new();
        let mut current = Some(leaf_id);
        while let Some(class_id) = current {
            let descriptor = self
                .graph
                .class_descriptor(class_id)
                .ok_or(GraphError::ClassNotDefined(class_id))?;
            chain.push(class_id);
            current = descriptor.superclass;
        }
        chain.reverse();

        let mut class_data = Vec::with_capacity(chain.len());
        for class_id in chain {
            let descriptor = self
                .graph
                .class_descriptor(class_id)
                .ok_or(GraphError::ClassNotDefined(class_id))?;
            let supplied = values.iter().find(|value| value.name == descriptor.name);
            let mut fields = Vec::with_capacity(descriptor.fields.len());

            if let Some(supplied) = supplied {
                for name in supplied.fields.keys() {
                    if !descriptor.fields.iter().any(|field| &field.name == name) {
                        return Err(WireError::MissingField {
                            class: descriptor.name.clone(),
                            field: name.clone(),
                        });
                    }
                }
            }

            for field in &descriptor.fields {
                let value = supplied
                    .and_then(|class_values| class_values.fields.get(&field.name))
                    .cloned()
                    .unwrap_or_else(|| default_field_value(field.type_code));
                fields.push(value);
            }

            class_data.push(ClassData {
                class: class_id,
                fields,
                custom_data: supplied.map_or_else(Vec::new, |value| value.custom_data.clone()),
            });
        }

        let node = self.graph.reserve_node()?;
        self.graph
            .define_node(node, ValueNode::Object { class_data })?;
        Ok(node)
    }

    fn ensure_class(&mut self, name: &str) -> Result<ClassId, WireError> {
        if let Some(class_id) = self.class_ids.get(name) {
            return Ok(*class_id);
        }
        if name == CLIENT_HOLDER {
            let class_id = self.graph.reserve_class()?;
            self.class_ids.insert(name.to_owned(), class_id);
            self.graph.define_class(
                class_id,
                ClassDescriptor {
                    name: CLIENT_HOLDER.to_owned(),
                    serial_version_uid: -8790816357236262756,
                    flags: 0x02,
                    fields: vec![
                        ClassField {
                            name: "leasePeriod".into(),
                            type_code: b'J',
                            signature: None,
                        },
                        ClassField {
                            name: "config".into(),
                            type_code: b'L',
                            signature: Some("Ljava/util/Map;".into()),
                        },
                        ClassField {
                            name: "sessionId".into(),
                            type_code: b'L',
                            signature: Some("Ljava/lang/String;".into()),
                        },
                    ],
                    proxy_interfaces: vec![],
                    annotations: vec![],
                    superclass: None,
                },
            )?;
            return Ok(class_id);
        }

        let schema = xmage_protocol::generated::JAVA_CLASSES
            .iter()
            .find(|class| class.name == name)
            .ok_or_else(|| WireError::UnknownClass(name.to_owned()))?;

        let class_id = self.graph.reserve_class()?;
        self.class_ids.insert(name.to_owned(), class_id);
        let superclass = match schema.super_class {
            Some(parent) => Some(self.ensure_class(parent)?),
            None => None,
        };
        let fields = schema
            .fields
            .iter()
            .map(|field| ClassField {
                name: field.name.to_owned(),
                type_code: field.type_code,
                signature: field.signature.map(str::to_owned),
            })
            .collect();

        self.graph.define_class(
            class_id,
            ClassDescriptor {
                name: schema.name.to_owned(),
                serial_version_uid: schema.serial_version_uid,
                flags: schema.flags,
                fields,
                proxy_interfaces: vec![],
                annotations: vec![],
                superclass,
            },
        )?;
        Ok(class_id)
    }
}

fn java_string_bucket(value: &str, capacity: usize) -> usize {
    let hash = value.encode_utf16().fold(0_u32, |hash, unit| {
        hash.wrapping_mul(31).wrapping_add(u32::from(unit))
    });
    let spread = hash ^ (hash >> 16);
    (spread as usize) & capacity.saturating_sub(1)
}

fn default_field_value(type_code: u8) -> FieldValue {
    match type_code {
        b'Z' => FieldValue::Primitive(PrimitiveValue::Boolean(false)),
        b'B' => FieldValue::Primitive(PrimitiveValue::Byte(0)),
        b'C' => FieldValue::Primitive(PrimitiveValue::Char(0)),
        b'S' => FieldValue::Primitive(PrimitiveValue::Short(0)),
        b'I' => FieldValue::Primitive(PrimitiveValue::Int(0)),
        b'J' => FieldValue::Primitive(PrimitiveValue::Long(0)),
        b'F' => FieldValue::Primitive(PrimitiveValue::Float(0.0)),
        b'D' => FieldValue::Primitive(PrimitiveValue::Double(0.0)),
        b'L' | b'[' => FieldValue::Reference(None),
        _ => FieldValue::Reference(None),
    }
}

fn class_data_for(graph: &ObjectGraph, root: NodeId) -> Result<(&[ClassData], String), WireError> {
    let Some(ValueNode::Object { class_data }) = graph.node(root) else {
        return Err(WireError::WrongRootType {
            expected: "serializable object".into(),
            actual: format!("{:?}", graph.node(root)),
        });
    };
    let name = class_data
        .last()
        .and_then(|data| graph.class(data.class))
        .map(|descriptor| descriptor.name.clone())
        .ok_or_else(|| WireError::WrongRootType {
            expected: "serializable object".into(),
            actual: "object without class data".into(),
        })?;
    Ok((class_data, name))
}

fn field_value<'a>(
    graph: &'a ObjectGraph,
    data: &'a [ClassData],
    class_name: &str,
    field_name: &str,
) -> Result<&'a FieldValue, WireError> {
    for class_data in data {
        let Some(descriptor) = graph.class(class_data.class) else {
            continue;
        };
        if descriptor.name != class_name {
            continue;
        }
        let index = descriptor
            .fields
            .iter()
            .position(|field| field.name == field_name)
            .ok_or_else(|| WireError::MissingField {
                class: class_name.into(),
                field: field_name.into(),
            })?;
        return class_data
            .fields
            .get(index)
            .ok_or_else(|| WireError::WrongFieldType {
                class: class_name.into(),
                field: field_name.into(),
            });
    }
    Err(WireError::MissingField {
        class: class_name.into(),
        field: field_name.into(),
    })
}

fn reference_field(
    graph: &ObjectGraph,
    data: &[ClassData],
    class_name: &str,
    field_name: &str,
) -> Result<Option<NodeId>, WireError> {
    match field_value(graph, data, class_name, field_name)? {
        FieldValue::Reference(value) => Ok(*value),
        FieldValue::Primitive(_) => Err(WireError::WrongFieldType {
            class: class_name.into(),
            field: field_name.into(),
        }),
    }
}

fn string_node(graph: &ObjectGraph, node: Option<NodeId>) -> Result<Option<String>, WireError> {
    let Some(node) = node else { return Ok(None) };
    match graph.node(node) {
        Some(ValueNode::String(value)) => value
            .try_to_string()
            .map(Some)
            .ok_or(WireError::InvalidUtf16),
        _ => Err(WireError::WrongFieldType {
            class: "java.lang.String".into(),
            field: "value".into(),
        }),
    }
}

fn bool_field(
    graph: &ObjectGraph,
    data: &[ClassData],
    class_name: &str,
    field_name: &str,
) -> Result<bool, WireError> {
    match field_value(graph, data, class_name, field_name)? {
        FieldValue::Primitive(PrimitiveValue::Boolean(value)) => Ok(*value),
        _ => Err(WireError::WrongFieldType {
            class: class_name.into(),
            field: field_name.into(),
        }),
    }
}

fn reference_array(
    graph: &ObjectGraph,
    node: Option<NodeId>,
) -> Result<Vec<Option<NodeId>>, WireError> {
    let Some(node) = node else { return Ok(vec![]) };
    match graph.node(node) {
        Some(ValueNode::Array {
            elements: ArrayElements::References(elements),
            ..
        }) => Ok(elements.clone()),
        _ => Err(WireError::WrongFieldType {
            class: "Java array".into(),
            field: "elements".into(),
        }),
    }
}

pub fn decode_invocation_request(
    graph: &ObjectGraph,
    root: NodeId,
) -> Result<InvocationRequestView, WireError> {
    let (data, name) = class_data_for(graph, root)?;
    if name != INVOCATION_REQUEST {
        return Err(WireError::WrongRootType {
            expected: INVOCATION_REQUEST.into(),
            actual: name,
        });
    }
    Ok(InvocationRequestView {
        session_id: string_node(
            graph,
            reference_field(graph, data, INVOCATION_REQUEST, "sessionId")?,
        )?,
        subsystem: string_node(
            graph,
            reference_field(graph, data, INVOCATION_REQUEST, "subsystem")?,
        )?,
        argument: reference_field(graph, data, INVOCATION_REQUEST, "arg")?,
        locator: reference_field(graph, data, INVOCATION_REQUEST, "locator")?,
        request_payload: reference_field(graph, data, INVOCATION_REQUEST, "requestPayload")?,
        return_payload: reference_field(graph, data, INVOCATION_REQUEST, "returnPayload")?,
    })
}

pub fn decode_invocation_response(
    graph: &ObjectGraph,
    root: NodeId,
) -> Result<InvocationResponseView, WireError> {
    let (data, name) = class_data_for(graph, root)?;
    if name != INVOCATION_RESPONSE {
        return Err(WireError::WrongRootType {
            expected: INVOCATION_RESPONSE.into(),
            actual: name,
        });
    }
    Ok(InvocationResponseView {
        session_id: string_node(
            graph,
            reference_field(graph, data, INVOCATION_RESPONSE, "sessionId")?,
        )?,
        is_exception: bool_field(graph, data, INVOCATION_RESPONSE, "isException")?,
        result: reference_field(graph, data, INVOCATION_RESPONSE, "result")?,
        payload: reference_field(graph, data, INVOCATION_RESPONSE, "payload")?,
    })
}

pub fn decode_internal_invocation(
    graph: &ObjectGraph,
    root: NodeId,
) -> Result<InternalInvocationView, WireError> {
    let (data, name) = class_data_for(graph, root)?;
    if name != "org.jboss.remoting.invocation.InternalInvocation" {
        return Err(WireError::WrongRootType {
            expected: "org.jboss.remoting.invocation.InternalInvocation".into(),
            actual: name,
        });
    }
    let method_name = string_node(
        graph,
        reference_field(graph, data, REMOTE_INVOCATION, "methodName")?,
    )?
    .ok_or_else(|| WireError::MissingField {
        class: REMOTE_INVOCATION.into(),
        field: "methodName".into(),
    })?;
    let parameters = reference_array(
        graph,
        reference_field(graph, data, REMOTE_INVOCATION, "params")?,
    )?;
    Ok(InternalInvocationView {
        method_name,
        parameters,
    })
}

pub fn decode_invoker_locator(
    graph: &ObjectGraph,
    root: NodeId,
) -> Result<InvokerLocatorView, WireError> {
    let (data, name) = class_data_for(graph, root)?;
    if name != INVOKER_LOCATOR {
        return Err(WireError::WrongRootType {
            expected: INVOKER_LOCATOR.into(),
            actual: name,
        });
    }

    let port = match field_value(graph, data, INVOKER_LOCATOR, "port")? {
        FieldValue::Primitive(PrimitiveValue::Int(value)) => *value,
        _ => {
            return Err(WireError::WrongFieldType {
                class: INVOKER_LOCATOR.into(),
                field: "port".into(),
            });
        }
    };

    Ok(InvokerLocatorView {
        protocol: string_node(
            graph,
            reference_field(graph, data, INVOKER_LOCATOR, "protocol")?,
        )?,
        host: string_node(
            graph,
            reference_field(graph, data, INVOKER_LOCATOR, "host")?,
        )?,
        port,
        path: string_node(
            graph,
            reference_field(graph, data, INVOKER_LOCATOR, "path")?,
        )?,
        original_url: string_node(
            graph,
            reference_field(graph, data, INVOKER_LOCATOR, "originalURL")?,
        )?,
        query: string_node(
            graph,
            reference_field(graph, data, INVOKER_LOCATOR, "query")?,
        )?,
        uri: string_node(graph, reference_field(graph, data, INVOKER_LOCATOR, "uri")?)?,
        parameters: reference_field(graph, data, INVOKER_LOCATOR, "parameters")?,
    })
}

pub fn decode_name_based_invocation(
    graph: &ObjectGraph,
    root: NodeId,
) -> Result<NameBasedInvocationView, WireError> {
    let (data, name) = class_data_for(graph, root)?;
    if name != NAME_BASED_INVOCATION {
        return Err(WireError::WrongRootType {
            expected: NAME_BASED_INVOCATION.into(),
            actual: name,
        });
    }

    let method_name = string_node(
        graph,
        reference_field(graph, data, REMOTE_INVOCATION, "methodName")?,
    )?
    .ok_or_else(|| WireError::MissingField {
        class: REMOTE_INVOCATION.into(),
        field: "methodName".into(),
    })?;
    let parameters = reference_array(
        graph,
        reference_field(graph, data, REMOTE_INVOCATION, "params")?,
    )?;
    let signature_refs = reference_array(
        graph,
        reference_field(graph, data, NAME_BASED_INVOCATION, "sig")?,
    )?;

    let mut signature = Vec::with_capacity(signature_refs.len());
    for (index, node) in signature_refs.into_iter().enumerate() {
        signature.push(
            string_node(graph, node)?.ok_or(WireError::InvalidArrayElement {
                class: STRING_ARRAY.into(),
                index,
            })?,
        );
    }
    Ok(NameBasedInvocationView {
        method_name,
        parameters,
        signature,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn string_map_entries(graph: &ObjectGraph, map_node: NodeId) -> Vec<(String, NodeId)> {
        let Some(ValueNode::Object { class_data }) = graph.node(map_node) else {
            panic!("expected HashMap object");
        };
        let map_data = class_data
            .iter()
            .find(|data| {
                graph
                    .class(data.class)
                    .is_some_and(|descriptor| descriptor.name == HASH_MAP)
            })
            .expect("HashMap class data");
        let mut values = map_data.custom_data.iter();
        let mut entries = Vec::new();
        while let Some(item) = values.next() {
            let CustomData::Value(key_node) = item else {
                continue;
            };
            let CustomData::Value(value_node) = values.next().expect("HashMap value") else {
                panic!("HashMap value should be a value node");
            };
            let Some(ValueNode::String(key)) = graph.node(*key_node) else {
                panic!("HashMap key should be a String");
            };
            entries.push((key.try_to_string().unwrap(), *value_node));
        }
        entries
    }

    #[test]
    fn locator_uris_bracket_ipv6_hosts_but_leave_ipv4_hosts_unchanged() {
        assert_eq!(locator_uri_host("127.0.0.1"), "127.0.0.1");
        assert_eq!(locator_uri_host("2001:db8::1"), "[2001:db8::1]");
        assert_eq!(locator_uri_host("[2001:db8::1]"), "[2001:db8::1]");
    }

    #[test]
    fn rpc_arguments_reject_null_primitives_and_wrong_existing_node_classes() {
        let mut builder = InvocationBuilder::new();
        assert!(!builder.argument_matches_java_type(&RpcArgument::Null, "boolean"));
        assert!(!builder.argument_matches_java_type(&RpcArgument::Null, "int"));
        assert!(builder.argument_matches_java_type(&RpcArgument::Null, "java.lang.String"));

        let string = builder.add_string("already built").unwrap();
        let existing = RpcArgument::Existing(string);
        assert!(builder.argument_matches_java_type(&existing, "java.lang.String"));
        assert!(builder.argument_matches_java_type(&existing, "java.lang.Object"));
        assert!(!builder.argument_matches_java_type(&existing, "java.util.UUID"));

        let linked_set = builder.add_linked_hash_set(&[]).unwrap();
        let existing_set = RpcArgument::Existing(linked_set);
        assert!(builder.argument_matches_java_type(&existing_set, "java.util.LinkedHashSet"));
        assert!(builder.argument_matches_java_type(&existing_set, "java.util.HashSet"));
        assert!(builder.argument_matches_java_type(&existing_set, "java.lang.Object"));
        assert!(!builder.argument_matches_java_type(&existing_set, "java.util.UUID"));

        assert!(!builder.argument_matches_java_type(
            &RpcArgument::Existing(NodeId(u32::MAX)),
            "java.lang.String"
        ));
    }

    #[test]
    fn uuid_set_bytes_match_the_stock_jdk_fixture_when_available() {
        let Ok(fixture_path) = std::env::var("XMAGE_UUID_SET_FIXTURE") else {
            return;
        };
        let expected = std::fs::read(&fixture_path)
            .unwrap_or_else(|error| panic!("could not read {fixture_path}: {error}"));

        let mut builder = InvocationBuilder::new();
        let set = builder
            .add_uuid_set(&[
                0x1234_5678_9abc_def0_0fed_cba9_8765_4321,
                0x1111_2222_3333_4444_5555_6666_7777_8888,
            ])
            .unwrap();
        builder.graph.add_root(set).unwrap();
        let graph = builder.graph.finish().unwrap();
        let actual = encode_stream(
            &graph,
            &[StreamItem::Object(set)],
            DecodeLimits::default(),
        )
        .unwrap();

        assert_eq!(
            actual, expected,
            "Rust UUID Set serialization differs from stock JDK ObjectOutputStream"
        );
    }

    #[test]
    fn builds_schema_catalogued_draft_pick_with_a_real_uuid_linked_hash_set() {
        let first = 0x1234_5678_9abc_def0_0fed_cba9_8765_4321;
        let second = 0x1111_2222_3333_4444_5555_6666_7777_8888;
        let arguments = [
            RpcArgument::Uuid(0xaaaa),
            RpcArgument::String("player-session".into()),
            RpcArgument::Uuid(0xbbbb),
            RpcArgument::UuidSet(vec![first, first, second]),
        ];
        let builder = InvocationBuilder::new();
        assert!(builder.argument_matches_java_type(&arguments[3], "java.util.Set"));
        assert!(builder.argument_matches_java_type(&arguments[3], "java.util.Collection"));
        assert!(builder.argument_matches_java_type(&arguments[3], "java.lang.Object"));
        assert!(!builder.argument_matches_java_type(&arguments[3], "java.util.UUID"));

        let message = builder
            .build_mage_server_call_from_catalog(
                "sendDraftCardPick",
                &arguments,
                "transport-session",
                &[],
            )
            .unwrap();
        let decoded = xmage_java_ser::decode_stream(
            &message.encode(DecodeLimits::default()).unwrap(),
            DecodeLimits::default(),
        )
        .unwrap();
        let request = decode_invocation_request(&decoded.graph, decoded.graph.roots()[0]).unwrap();
        let invocation = decode_name_based_invocation(
            &decoded.graph,
            request.argument.expect("draft-pick invocation"),
        )
        .unwrap();
        assert_eq!(invocation.method_name, "sendDraftCardPick");
        assert_eq!(invocation.signature[3], "java.util.Set");

        let set_node = invocation.parameters[3].expect("UUID Set parameter");
        let ValueNode::Object { class_data } = decoded.graph.node(set_node).unwrap() else {
            panic!("UUID Set should be a Java object");
        };
        assert!(class_data.iter().any(|data| {
            decoded
                .graph
                .class(data.class)
                .is_some_and(|class| class.name == "java.util.LinkedHashSet")
        }));
        let hash_set = class_data
            .iter()
            .find(|data| {
                decoded
                    .graph
                    .class(data.class)
                    .is_some_and(|class| class.name == "java.util.HashSet")
            })
            .expect("HashSet superclass data");
        let values = hash_set
            .custom_data
            .iter()
            .filter_map(|item| match item {
                CustomData::Value(node) => Some(*node),
                CustomData::Block(_) | CustomData::Null => None,
            })
            .collect::<Vec<_>>();
        assert_eq!(values.len(), 2);
        for node in values {
            let ValueNode::Object { class_data } = decoded.graph.node(node).unwrap() else {
                panic!("Set values should be UUID objects");
            };
            assert!(class_data.iter().any(|data| {
                decoded
                    .graph
                    .class(data.class)
                    .is_some_and(|class| class.name == "java.util.UUID")
            }));
        }
    }

    #[test]
    fn typed_rpc_arguments_cover_every_catalogued_parameter_type() {
        let match_options = MatchOptionsConfig {
            name: String::new(),
            password: None,
            game_type: "Two Player Duel".into(),
            deck_type: "Constructed - Freeform".into(),
            player_types: vec!["HUMAN".into(), "HUMAN".into()],
            skill_level: "CASUAL".into(),
            match_time_limit: "MIN__25".into(),
            match_buffer_time: "NONE".into(),
            mulligan_type: "GAME_DEFAULT".into(),
            rated: false,
            spectators_allowed: true,
            limited: false,
            multi_player: false,
            wins_needed: 2,
        };
        let arguments = [
            (RpcArgument::String("value".into()), "java.lang.String"),
            (RpcArgument::String("object value".into()), "java.lang.Object"),
            (RpcArgument::Boolean(true), "boolean"),
            (RpcArgument::Long(1), "long"),
            (RpcArgument::Uuid(1), "java.util.UUID"),
            (RpcArgument::Integer(1), "int"),
            (RpcArgument::Boolean(true), "java.lang.Boolean"),
            (RpcArgument::Integer(1), "java.lang.Integer"),
            (RpcArgument::UuidSet(vec![1]), "java.util.Set"),
            (
                RpcArgument::MageVersion {
                    major: 1,
                    minor: 4,
                    release: 64,
                    build_time: String::new(),
                    release_info: String::new(),
                },
                "mage.utils.MageVersion",
            ),
            (RpcArgument::UserData(Box::default()), "mage.players.net.UserData"),
            (
                RpcArgument::DeckCardLists {
                    name: "Deck".into(),
                    author: String::new(),
                    cards: Vec::new(),
                    sideboard: Vec::new(),
                },
                "mage.cards.decks.DeckCardLists",
            ),
            (
                RpcArgument::MatchOptions(Box::new(match_options.clone())),
                "mage.game.match.MatchOptions",
            ),
            (
                RpcArgument::TournamentOptions(Box::new(TournamentOptionsConfig {
                    minimum_rating: 0,
                    number_rounds: 0,
                    plane_chase: false,
                    quit_ratio: 0,
                    watching_allowed: true,
                    limited_options: None,
                    match_options,
                    name: "Tournament".into(),
                    password: None,
                    player_types: vec!["HUMAN".into(), "HUMAN".into()],
                    tournament_type: "SWISS".into(),
                })),
                "mage.game.tournament.TournamentOptions",
            ),
            (
                RpcArgument::Enum {
                    class_name: "mage.players.PlayerType".into(),
                    constant: "HUMAN".into(),
                },
                "mage.players.PlayerType",
            ),
            (
                RpcArgument::Enum {
                    class_name: "mage.constants.PlayerAction".into(),
                    constant: "CONCEDE".into(),
                },
                "mage.constants.PlayerAction",
            ),
            (
                RpcArgument::Enum {
                    class_name: "mage.constants.ManaType".into(),
                    constant: "BLUE".into(),
                },
                "mage.constants.ManaType",
            ),
            (RpcArgument::Null, "java.lang.Object"),
        ];

        let builder = InvocationBuilder::new();
        for (argument, java_type) in arguments {
            assert!(
                builder.argument_matches_java_type(&argument, java_type),
                "typed argument {argument:?} should match {java_type}"
            );
        }
    }

    fn catalogued_argument(java_type: &str) -> RpcArgument {
        use xmage_protocol::generated::JAVA_CLASSES;

        match java_type {
            "java.lang.String" => RpcArgument::String("fixture".into()),
            "boolean" | "java.lang.Boolean" => RpcArgument::Boolean(false),
            "int" | "java.lang.Integer" => RpcArgument::Integer(1),
            "long" => RpcArgument::Long(1),
            "java.util.UUID" => RpcArgument::Uuid(1),
            "java.util.Set" => RpcArgument::UuidSet(Vec::new()),
            "java.lang.Object" => RpcArgument::Null,
            "mage.utils.MageVersion" => RpcArgument::MageVersion {
                major: 1,
                minor: 4,
                release: 64,
                build_time: "fixture".into(),
                release_info: "1.4.64-V1".into(),
            },
            "mage.players.net.UserData" => RpcArgument::UserData(Box::default()),
            "mage.cards.decks.DeckCardLists" => RpcArgument::DeckCardLists {
                name: "fixture".into(),
                author: "fixture".into(),
                cards: Vec::new(),
                sideboard: Vec::new(),
            },
            "mage.game.match.MatchOptions" => RpcArgument::MatchOptions(Box::new(
                MatchOptionsConfig {
                    name: "fixture".into(),
                    password: None,
                    game_type: "Two Player Duel".into(),
                    deck_type: "Constructed - Freeform".into(),
                    player_types: vec!["HUMAN".into(), "HUMAN".into()],
                    skill_level: "CASUAL".into(),
                    match_time_limit: "MIN__25".into(),
                    match_buffer_time: "NONE".into(),
                    mulligan_type: "GAME_DEFAULT".into(),
                    rated: false,
                    spectators_allowed: true,
                    limited: false,
                    multi_player: false,
                    wins_needed: 2,
                },
            )),
            "mage.game.tournament.TournamentOptions" => {
                RpcArgument::TournamentOptions(Box::new(TournamentOptionsConfig {
                    minimum_rating: 0,
                    number_rounds: 1,
                    plane_chase: false,
                    quit_ratio: 100,
                    watching_allowed: true,
                    limited_options: None,
                    match_options: MatchOptionsConfig {
                        name: "fixture".into(),
                        password: None,
                        game_type: "Two Player Duel".into(),
                        deck_type: "Constructed - Freeform".into(),
                        player_types: vec!["HUMAN".into(), "HUMAN".into()],
                        skill_level: "CASUAL".into(),
                        match_time_limit: "MIN__25".into(),
                        match_buffer_time: "NONE".into(),
                        mulligan_type: "GAME_DEFAULT".into(),
                        rated: false,
                        spectators_allowed: true,
                        limited: false,
                        multi_player: false,
                        wins_needed: 2,
                    },
                    name: "fixture".into(),
                    password: None,
                    player_types: vec!["HUMAN".into(), "HUMAN".into()],
                    tournament_type: "SWISS".into(),
                }))
            }
            enum_type => {
                let descriptor = JAVA_CLASSES
                    .iter()
                    .find(|class| class.name == enum_type && class.is_enum)
                    .unwrap_or_else(|| panic!("unsupported MageServer parameter type {enum_type}"));
                let constant = descriptor
                    .enum_constants
                    .first()
                    .unwrap_or_else(|| panic!("Java enum {enum_type} has no constants"));
                RpcArgument::Enum {
                    class_name: enum_type.to_owned(),
                    constant: (*constant).to_owned(),
                }
            }
        }
    }

    #[test]
    fn every_catalogued_mageserver_method_builds_with_its_exact_wire_signature() {
        use xmage_protocol::generated::MAGE_SERVER_METHODS;

        assert_eq!(MAGE_SERVER_METHODS.len(), 70);
        for method in MAGE_SERVER_METHODS {
            let arguments = method
                .params
                .iter()
                .map(|parameter| catalogued_argument(parameter.java_type))
                .collect::<Vec<_>>();
            let message = InvocationBuilder::new()
                .build_mage_server_call_from_catalog(
                    method.name,
                    &arguments,
                    "route-coverage-session",
                    &[],
                )
                .unwrap_or_else(|error| {
                    panic!("{} should build from its schema signature: {error}", method.name)
                });

            let encoded = message.encode(DecodeLimits::default()).unwrap();
            let decoded = xmage_java_ser::decode_stream(&encoded, DecodeLimits::default()).unwrap();
            let root = *decoded.graph.roots().first().expect("one invocation root");
            let request = decode_invocation_request(&decoded.graph, root).unwrap();
            let invocation = decode_name_based_invocation(
                &decoded.graph,
                request.argument.expect("MageServer invocation argument"),
            )
            .unwrap();

            assert_eq!(invocation.method_name, method.name);
            assert_eq!(
                invocation.signature,
                method.params.iter().map(|parameter| parameter.java_type).collect::<Vec<_>>(),
                "wire signature drift for {}",
                method.name
            );
            assert_eq!(invocation.parameters.len(), method.params.len());
        }
    }

    #[test]
    fn builds_catalogued_room_create_tournament_with_typed_options() {
        let match_options = MatchOptionsConfig {
            name: String::new(),
            password: None,
            game_type: "Two Player Duel".into(),
            deck_type: "Constructed - Freeform".into(),
            player_types: vec!["HUMAN".into(), "HUMAN".into()],
            skill_level: "CASUAL".into(),
            match_time_limit: "MIN__25".into(),
            match_buffer_time: "NONE".into(),
            mulligan_type: "GAME_DEFAULT".into(),
            rated: false,
            spectators_allowed: true,
            limited: true,
            multi_player: false,
            wins_needed: 2,
        };
        let tournament = TournamentOptionsConfig {
            minimum_rating: 0,
            number_rounds: 3,
            plane_chase: false,
            quit_ratio: 100,
            watching_allowed: true,
            limited_options: Some(LimitedOptionsConfig {
                construction_time: 25,
                is_jumpstart: false,
                is_random: false,
                is_reshuffled: false,
                is_rich_man: false,
                number_boosters: 6,
                draft_cube_name: None,
                jumpstart_packs: None,
                sets: vec!["M21".into(), "KHM".into()],
            }),
            match_options,
            name: "Friday Draft".into(),
            password: None,
            player_types: vec!["HUMAN".into(), "HUMAN".into()],
            tournament_type: "SWISS".into(),
        };
        let fixture_options = tournament.clone();
        let arguments = [
            RpcArgument::String("player-session".into()),
            RpcArgument::Uuid(0x1234),
            RpcArgument::TournamentOptions(Box::new(tournament)),
        ];
        let message = InvocationBuilder::new()
            .build_mage_server_call_from_catalog(
                "roomCreateTournament",
                &arguments,
                "transport-session",
                &[],
            )
            .unwrap();
        let decoded = xmage_java_ser::decode_stream(
            &message.encode(DecodeLimits::default()).unwrap(),
            DecodeLimits::default(),
        )
        .unwrap();
        let request = decode_invocation_request(&decoded.graph, decoded.graph.roots()[0]).unwrap();
        let invocation = decode_name_based_invocation(
            &decoded.graph,
            request.argument.expect("roomCreateTournament invocation"),
        )
        .unwrap();
        assert_eq!(invocation.method_name, "roomCreateTournament");
        assert_eq!(invocation.signature[2], "mage.game.tournament.TournamentOptions");

        let options = invocation.parameters[2].expect("TournamentOptions parameter");
        let ValueNode::Object { class_data } = decoded.graph.node(options).unwrap() else {
            panic!("TournamentOptions should be a Java object");
        };
        assert!(class_data.iter().any(|data| {
            decoded
                .graph
                .class(data.class)
                .is_some_and(|class| class.name == "mage.game.tournament.TournamentOptions")
        }));

        if let Ok(fixture_path) = std::env::var("XMAGE_TOURNAMENT_OPTIONS_FIXTURE") {
            let expected = std::fs::read(&fixture_path)
                .unwrap_or_else(|error| panic!("could not read {fixture_path}: {error}"));
            let mut builder = InvocationBuilder::new();
            let options = builder.add_tournament_options(&fixture_options).unwrap();
            builder.graph.add_root(options).unwrap();
            let graph = builder.graph.finish().unwrap();
            let actual = encode_stream(
                &graph,
                &[StreamItem::Object(options)],
                DecodeLimits::default(),
            )
            .unwrap();
            assert_eq!(
                actual, expected,
                "Rust TournamentOptions serialization differs from stock JDK ObjectOutputStream"
            );
        }
    }

    #[test]
    fn accepts_concrete_typed_values_for_object_rpc_parameters() {
        let arguments = [
            RpcArgument::Enum {
                class_name: "mage.constants.PlayerAction".into(),
                constant: "CONCEDE".into(),
            },
            RpcArgument::Uuid(0x1234),
            RpcArgument::String("player-session".into()),
            RpcArgument::Null,
        ];
        let message = InvocationBuilder::new()
            .build_mage_server_call_from_catalog(
                "sendPlayerAction",
                &arguments,
                "transport-session",
                &[],
            )
            .unwrap();
        let decoded = xmage_java_ser::decode_stream(
            &message.encode(DecodeLimits::default()).unwrap(),
            DecodeLimits::default(),
        )
        .unwrap();
        let request = decode_invocation_request(&decoded.graph, decoded.graph.roots()[0]).unwrap();
        let invocation = decode_name_based_invocation(
            &decoded.graph,
            request.argument.expect("sendPlayerAction invocation"),
        )
        .unwrap();
        assert_eq!(invocation.method_name, "sendPlayerAction");
        assert_eq!(invocation.signature[3], "java.lang.Object");
        assert!(invocation.parameters[3].is_none());
    }

    #[test]
    fn builds_catalogued_room_create_table_with_typed_match_options() {
        let options = MatchOptionsConfig {
            name: "Fixture".into(),
            password: None,
            game_type: "Two Player Duel".into(),
            deck_type: "Constructed - Freeform".into(),
            player_types: vec!["HUMAN".into(), "COMPUTER_MAD".into()],
            skill_level: "CASUAL".into(),
            match_time_limit: "MIN__25".into(),
            match_buffer_time: "NONE".into(),
            mulligan_type: "GAME_DEFAULT".into(),
            rated: false,
            spectators_allowed: true,
            limited: false,
            multi_player: false,
            wins_needed: 2,
        };
        let arguments = [
            RpcArgument::String("player-session".into()),
            RpcArgument::Uuid(0x1234),
            RpcArgument::MatchOptions(Box::new(options)),
        ];
        let message = InvocationBuilder::new()
            .build_mage_server_call_from_catalog(
                "roomCreateTable",
                &arguments,
                "transport-session",
                &[],
            )
            .unwrap();
        let decoded = xmage_java_ser::decode_stream(
            &message.encode(DecodeLimits::default()).unwrap(),
            DecodeLimits::default(),
        )
        .unwrap();
        let request = decode_invocation_request(&decoded.graph, decoded.graph.roots()[0]).unwrap();
        let invocation = decode_name_based_invocation(
            &decoded.graph,
            request.argument.expect("roomCreateTable invocation"),
        )
        .unwrap();
        assert_eq!(invocation.method_name, "roomCreateTable");
        assert_eq!(invocation.signature[2], "mage.game.match.MatchOptions");

        let options = invocation.parameters[2].expect("MatchOptions parameter");
        let ValueNode::Object { class_data } = decoded.graph.node(options).unwrap() else {
            panic!("MatchOptions should be a Java object");
        };
        let match_options_data = class_data
            .iter()
            .find(|data| {
                decoded
                    .graph
                    .class(data.class)
                    .is_some_and(|class| class.name == "mage.game.match.MatchOptions")
            })
            .expect("MatchOptions class data");

        let reference_field = |name: &str| {
            let field_index = decoded
                .graph
                .class(match_options_data.class)
                .unwrap()
                .fields
                .iter()
                .position(|field| field.name == name)
                .unwrap_or_else(|| panic!("MatchOptions has no {name} field"));
            let Some(FieldValue::Reference(Some(node))) =
                match_options_data.fields.get(field_index)
            else {
                panic!("{name} should be a non-null Java reference");
            };
            *node
        };

        let player_types_node = reference_field("playerTypes");
        let ValueNode::Object { class_data: player_types_data } =
            decoded.graph.node(player_types_node).unwrap()
        else {
            panic!("playerTypes should be a Java ArrayList");
        };
        let list_class = player_types_data
            .iter()
            .find(|data| {
                decoded
                    .graph
                    .class(data.class)
                    .is_some_and(|class| class.name == "java.util.ArrayList")
            })
            .expect("playerTypes ArrayList class data");
        let player_types = list_class
            .custom_data
            .iter()
            .filter_map(|item| match item {
                CustomData::Value(node) => Some(*node),
                _ => None,
            })
            .collect::<Vec<_>>();
        assert_eq!(player_types.len(), 2);
        for (node, expected) in player_types.iter().zip(["HUMAN", "COMPUTER_MAD"]) {
            let ValueNode::Enum { class, constant } = decoded.graph.node(*node).unwrap() else {
                panic!("playerTypes entries should be PlayerType enums");
            };
            assert_eq!(
                decoded.graph.class(*class).unwrap().name,
                "mage.players.PlayerType"
            );
            assert_eq!(constant.try_to_string().as_deref(), Some(expected));
        }

        for (field, class_name, expected) in [
            ("skillLevel", "mage.constants.SkillLevel", "CASUAL"),
            ("matchTimeLimit", "mage.constants.MatchTimeLimit", "MIN__25"),
            ("matchBufferTime", "mage.constants.MatchBufferTime", "NONE"),
            ("mulliganType", "mage.game.mulligan.MulliganType", "GAME_DEFAULT"),
        ] {
            let ValueNode::Enum { class, constant } =
                decoded.graph.node(reference_field(field)).unwrap()
            else {
                panic!("{field} should be a Java enum");
            };
            assert_eq!(decoded.graph.class(*class).unwrap().name, class_name);
            assert_eq!(constant.try_to_string().as_deref(), Some(expected));
        }
    }

    #[test]
    fn builds_catalogued_connect_set_user_data_with_typed_user_data() {
        let arguments = [
            RpcArgument::String("user-id".into()),
            RpcArgument::UserData(Box::default()),
            RpcArgument::String("player-session".into()),
            RpcArgument::String("username".into()),
        ];
        let message = InvocationBuilder::new()
            .build_mage_server_call_from_catalog(
                "connectSetUserData",
                &arguments,
                "transport-session",
                &[],
            )
            .unwrap();
        let decoded = xmage_java_ser::decode_stream(
            &message.encode(DecodeLimits::default()).unwrap(),
            DecodeLimits::default(),
        )
        .unwrap();
        let request = decode_invocation_request(&decoded.graph, decoded.graph.roots()[0]).unwrap();
        let invocation = decode_name_based_invocation(
            &decoded.graph,
            request.argument.expect("connectSetUserData invocation"),
        )
        .unwrap();
        assert_eq!(invocation.method_name, "connectSetUserData");
        assert_eq!(invocation.signature[1], "mage.players.net.UserData");

        let user_data = invocation.parameters[1].expect("UserData parameter");
        let ValueNode::Object { class_data } = decoded.graph.node(user_data).unwrap() else {
            panic!("UserData should be a Java object");
        };
        assert!(class_data.iter().any(|data| {
            decoded
                .graph
                .class(data.class)
                .is_some_and(|class| class.name == "mage.players.net.UserData")
        }));
    }

    #[test]
    fn builds_catalogued_deck_save_with_typed_deck_card_lists() {
        let arguments = [
            RpcArgument::String("player-session".into()),
            RpcArgument::Uuid(0x1234),
            RpcArgument::DeckCardLists {
                name: "Fixture".into(),
                author: "Tester".into(),
                cards: vec![DeckCardEntry {
                    amount: 2,
                    card_name: "Island".into(),
                    set_code: "M21".into(),
                    card_number: "265".into(),
                }],
                sideboard: vec![],
            },
        ];
        let message = InvocationBuilder::new()
            .build_mage_server_call_from_catalog(
                "deckSave",
                &arguments,
                "transport-session",
                &[],
            )
            .unwrap();
        let decoded = xmage_java_ser::decode_stream(
            &message.encode(DecodeLimits::default()).unwrap(),
            DecodeLimits::default(),
        )
        .unwrap();
        let request = decode_invocation_request(&decoded.graph, decoded.graph.roots()[0]).unwrap();
        let invocation = decode_name_based_invocation(
            &decoded.graph,
            request.argument.expect("deckSave invocation"),
        )
        .unwrap();
        assert_eq!(invocation.method_name, "deckSave");
        assert_eq!(invocation.signature[2], "mage.cards.decks.DeckCardLists");

        let deck = invocation.parameters[2].expect("DeckCardLists parameter");
        let ValueNode::Object { class_data } = decoded.graph.node(deck).unwrap() else {
            panic!("DeckCardLists should be a Java object");
        };
        assert!(class_data.iter().any(|data| {
            decoded
                .graph
                .class(data.class)
                .is_some_and(|class| class.name == "mage.cards.decks.DeckCardLists")
        }));
    }

    #[test]
    fn builds_catalogued_connect_admin_with_typed_mage_version() {
        let arguments = [
            RpcArgument::String("admin".into()),
            RpcArgument::String("password".into()),
            RpcArgument::MageVersion {
                major: 1,
                minor: 4,
                release: 64,
                build_time: "2026-12-27".into(),
                release_info: "1.4.64-V1".into(),
            },
        ];
        let builder = InvocationBuilder::new();
        let message = builder
            .build_mage_server_call_from_catalog(
                "connectAdmin",
                &arguments,
                "transport-session",
                &[],
            )
            .unwrap();
        let decoded = xmage_java_ser::decode_stream(
            &message.encode(DecodeLimits::default()).unwrap(),
            DecodeLimits::default(),
        )
        .unwrap();
        let request = decode_invocation_request(&decoded.graph, decoded.graph.roots()[0]).unwrap();
        let invocation = decode_name_based_invocation(
            &decoded.graph,
            request.argument.expect("connectAdmin invocation"),
        )
        .unwrap();
        assert_eq!(invocation.method_name, "connectAdmin");
        assert_eq!(invocation.signature[2], "mage.utils.MageVersion");

        let version = invocation.parameters[2].expect("MageVersion parameter");
        let ValueNode::Object { class_data } = decoded.graph.node(version).unwrap() else {
            panic!("MageVersion should be a Java object");
        };
        let data = class_data
            .iter()
            .find(|data| {
                decoded
                    .graph
                    .class(data.class)
                    .is_some_and(|class| class.name == "mage.utils.MageVersion")
            })
            .expect("MageVersion class data");
        let descriptor = decoded.graph.class(data.class).unwrap();
        assert_eq!(data.fields.len(), 5);
        for field in ["major", "minor", "release", "buildTime", "releaseInfo"] {
            assert!(descriptor.fields.iter().any(|value| value.name == field));
        }
    }

    #[test]
    fn match_options_bytes_match_the_stock_jdk_fixture_when_available() {
        let Ok(fixture_path) = std::env::var("XMAGE_MATCH_OPTIONS_FIXTURE") else {
            return;
        };
        let expected = std::fs::read(&fixture_path)
            .unwrap_or_else(|error| panic!("could not read {fixture_path}: {error}"));

        let mut builder = InvocationBuilder::new();
        let options = builder
            .add_match_options(&MatchOptionsConfig {
                name: "CI MatchOptions Fixture".into(),
                password: Some(String::new()),
                game_type: "Two Player Duel".into(),
                deck_type: "Constructed - Freeform".into(),
                player_types: vec!["HUMAN".into(); 2],
                skill_level: "CASUAL".into(),
                match_time_limit: "MIN__25".into(),
                match_buffer_time: "NONE".into(),
                mulligan_type: "GAME_DEFAULT".into(),
                rated: false,
                spectators_allowed: true,
                limited: false,
                multi_player: false,
                wins_needed: 2,
            })
            .unwrap();
        builder.graph.add_root(options).unwrap();
        let graph = builder.graph.finish().unwrap();
        let actual = encode_stream(
            &graph,
            &[StreamItem::Object(options)],
            DecodeLimits::default(),
        )
        .unwrap();

        assert_eq!(
            actual, expected,
            "Rust MatchOptions serialization differs from the stock XMage/JDK object stream"
        );
    }

    #[test]
    fn builds_match_options_with_pinned_enums_and_collection_types() {
        let mut builder = InvocationBuilder::new();
        let options = builder
            .add_match_options(&MatchOptionsConfig {
                name: "Friday Commander".into(),
                password: None,
                game_type: "Commander".into(),
                deck_type: "Commander".into(),
                player_types: vec!["HUMAN".into(); 4],
                skill_level: "CASUAL".into(),
                match_time_limit: "MIN__25".into(),
                match_buffer_time: "NONE".into(),
                mulligan_type: "GAME_DEFAULT".into(),
                rated: false,
                spectators_allowed: true,
                limited: false,
                multi_player: true,
                wins_needed: 1,
            })
            .unwrap();
        let message = builder
            .build_mage_server_call_from_catalog(
                "roomCreateTable",
                &[
                    RpcArgument::String("player-session".into()),
                    RpcArgument::Uuid(0x1234),
                    RpcArgument::Existing(options),
                ],
                "transport-session",
                &[],
            )
            .unwrap();
        let decoded = xmage_java_ser::decode_stream(
            &message.encode(DecodeLimits::default()).unwrap(),
            DecodeLimits::default(),
        )
        .unwrap();
        let request = decode_invocation_request(&decoded.graph, decoded.graph.roots()[0]).unwrap();
        let invocation = decode_name_based_invocation(
            &decoded.graph,
            request.argument.expect("roomCreateTable argument"),
        )
        .unwrap();
        assert_eq!(invocation.method_name, "roomCreateTable");
        assert_eq!(invocation.parameters.len(), 3);

        let options_node = invocation.parameters[2].expect("MatchOptions parameter");
        let ValueNode::Object { class_data } = decoded.graph.node(options_node).unwrap() else {
            panic!("MatchOptions should be a Java object");
        };
        let options_data = class_data
            .iter()
            .find(|data| {
                decoded.graph.class(data.class).unwrap().name
                    == "mage.game.match.MatchOptions"
            })
            .unwrap();
        let descriptor = decoded.graph.class(options_data.class).unwrap();
        let field_index = |name: &str| -> usize {
            descriptor.fields.iter().position(|field| field.name == name).unwrap()
        };
        assert!(matches!(
            options_data.fields[field_index("multiPlayer")],
            FieldValue::Primitive(PrimitiveValue::Boolean(true))
        ));
        assert!(matches!(
            options_data.fields[field_index("spectatorsAllowed")],
            FieldValue::Primitive(PrimitiveValue::Boolean(true))
        ));
        assert!(matches!(
            &options_data.fields[field_index("name")],
            FieldValue::Reference(Some(_))
        ));

        let reference_field = |name: &str| -> NodeId {
            match &options_data.fields[field_index(name)] {
                FieldValue::Reference(Some(node)) => *node,
                value => panic!("expected {name} reference, got {value:?}"),
            }
        };
        let collection_class = |node: NodeId| -> String {
            let ValueNode::Object { class_data } = decoded.graph.node(node).unwrap() else {
                panic!("expected collection object");
            };
            class_data
                .iter()
                .rev()
                .find_map(|data| decoded.graph.class(data.class).map(|class| class.name.clone()))
                .unwrap()
        };
        assert_eq!(collection_class(reference_field("bannedUsers")), "java.util.LinkedHashSet");
        assert_eq!(
            reference_field("globalEmblemCards"),
            reference_field("perPlayerEmblemCards"),
            "Collections.emptySet() fields must preserve the shared singleton object identity"
        );
        assert_eq!(
            collection_class(reference_field("globalEmblemCards")),
            "java.util.Collections$EmptySet"
        );
        assert_eq!(
            collection_class(reference_field("perPlayerEmblemCards")),
            "java.util.Collections$EmptySet"
        );
        assert_eq!(collection_class(reference_field("playerTypes")), "java.util.ArrayList");
        let ValueNode::Object { class_data: player_types_data } =
            decoded.graph.node(reference_field("playerTypes")).unwrap()
        else {
            panic!("playerTypes should be an ArrayList");
        };
        let players = player_types_data
            .iter()
            .flat_map(|data| data.custom_data.iter())
            .filter_map(|item| match item {
                CustomData::Value(node) => Some(*node),
                _ => None,
            })
            .collect::<Vec<_>>();
        assert_eq!(players.len(), 4);
        assert!(
            players.iter().all(|node| *node == players[0]),
            "HUMAN entries must share the Java enum singleton"
        );

        let ValueNode::Enum { constant, .. } =
            decoded.graph.node(reference_field("skillLevel")).unwrap()
        else {
            panic!("skillLevel should be an enum");
        };
        assert_eq!(constant.try_to_string().as_deref(), Some("CASUAL"));
        let ValueNode::Enum { constant, .. } =
            decoded.graph.node(reference_field("matchTimeLimit")).unwrap()
        else {
            panic!("matchTimeLimit should be an enum");
        };
        assert_eq!(constant.try_to_string().as_deref(), Some("MIN__25"));
        let ValueNode::Enum { constant, .. } =
            decoded.graph.node(reference_field("attackOption")).unwrap()
        else {
            panic!("attackOption should be an enum");
        };
        assert_eq!(constant.try_to_string().as_deref(), Some("MULTIPLE"));
        let ValueNode::String(password) =
            decoded.graph.node(reference_field("password")).unwrap()
        else {
            panic!("password should be a Java String");
        };
        assert_eq!(password.try_to_string().as_deref(), Some(""));
        let ValueNode::Enum { constant, .. } =
            decoded.graph.node(reference_field("range")).unwrap()
        else {
            panic!("range should be an enum");
        };
        assert_eq!(constant.try_to_string().as_deref(), Some("ALL"));
    }

    #[test]
    fn builds_computer_mad_room_join_table_with_schema_backed_deck_card_info() {
        let mut builder = InvocationBuilder::new();
        let deck = builder
            .add_deck_card_lists(
                "Commander Test",
                "XMage Client",
                &[DeckCardEntry {
                    amount: 1,
                    card_name: "Sol Ring".into(),
                    set_code: "CMM".into(),
                    card_number: "392".into(),
                }],
                &[DeckCardEntry {
                    amount: 1,
                    card_name: "Swords to Plowshares".into(),
                    set_code: "CMM".into(),
                    card_number: "62".into(),
                }],
            )
            .unwrap();
        let message = builder
            .build_mage_server_call_from_catalog(
                "roomJoinTable",
                &[
                    RpcArgument::String("player-session".into()),
                    RpcArgument::Uuid(0x1234),
                    RpcArgument::Uuid(0x5678),
                    RpcArgument::String("XMage Client".into()),
                    RpcArgument::Enum {
                        class_name: "mage.players.PlayerType".into(),
                        constant: "COMPUTER_MAD".into(),
                    },
                    RpcArgument::Integer(1),
                    RpcArgument::Existing(deck),
                    RpcArgument::String(String::new()),
                ],
                "transport-session",
                &[],
            )
            .unwrap();
        let decoded = xmage_java_ser::decode_stream(
            &message.encode(DecodeLimits::default()).unwrap(),
            DecodeLimits::default(),
        )
        .unwrap();
        let request = decode_invocation_request(&decoded.graph, decoded.graph.roots()[0]).unwrap();
        let invocation = decode_name_based_invocation(
            &decoded.graph,
            request.argument.expect("roomJoinTable argument"),
        )
        .unwrap();
        assert_eq!(invocation.method_name, "roomJoinTable");
        assert_eq!(invocation.parameters.len(), 8);
        assert_eq!(
            invocation.signature,
            vec![
                "java.lang.String",
                "java.util.UUID",
                "java.util.UUID",
                "java.lang.String",
                "mage.players.PlayerType",
                "int",
                "mage.cards.decks.DeckCardLists",
                "java.lang.String",
            ]
        );
        let ValueNode::String(player_name) = decoded
            .graph
            .node(invocation.parameters[3].expect("player name parameter"))
            .unwrap()
        else {
            panic!("player name should be a Java String");
        };
        assert_eq!(player_name.try_to_string().as_deref(), Some("XMage Client"));
        let ValueNode::Enum { class, constant } = decoded
            .graph
            .node(invocation.parameters[4].expect("player type parameter"))
            .unwrap()
        else {
            panic!("player type should be a Java enum");
        };
        assert_eq!(
            decoded.graph.class(*class).unwrap().name,
            "mage.players.PlayerType"
        );
        assert_eq!(constant.try_to_string().as_deref(), Some("COMPUTER_MAD"));
        let ValueNode::Object { class_data } = decoded
            .graph
            .node(invocation.parameters[5].expect("skill parameter"))
            .unwrap()
        else {
            panic!("skill should be boxed as java.lang.Integer");
        };
        let integer_data = class_data
            .iter()
            .find(|data| decoded.graph.class(data.class).unwrap().name == "java.lang.Integer")
            .unwrap();
        let integer_descriptor = decoded.graph.class(integer_data.class).unwrap();
        let value_index = integer_descriptor.fields
            .iter()
            .position(|field| field.name == "value")
            .unwrap();
        assert!(matches!(
            integer_data.fields[value_index],
            FieldValue::Primitive(PrimitiveValue::Int(1))
        ));
        let ValueNode::String(password) = decoded
            .graph
            .node(invocation.parameters[7].expect("password parameter"))
            .unwrap()
        else {
            panic!("password should be a Java String");
        };
        assert_eq!(password.try_to_string().as_deref(), Some(""));

        let deck_node = invocation.parameters[6].expect("DeckCardLists parameter");
        let ValueNode::Object { class_data } = decoded.graph.node(deck_node).unwrap() else {
            panic!("DeckCardLists should be a Java object");
        };
        assert!(class_data.iter().any(|data| {
            decoded.graph.class(data.class).unwrap().name == "mage.cards.decks.DeckCardLists"
        }));
        let deck_class = class_data
            .iter()
            .find(|data| {
                decoded.graph.class(data.class).unwrap().name == "mage.cards.decks.DeckCardLists"
            })
            .unwrap();
        let deck_descriptor = decoded.graph.class(deck_class.class).unwrap();
        let cards_index = deck_descriptor
            .fields
            .iter()
            .position(|field| field.name == "cards")
            .unwrap();
        let FieldValue::Reference(Some(cards_node)) = &deck_class.fields[cards_index] else {
            panic!("DeckCardLists.cards should reference an ArrayList");
        };
        let ValueNode::Object { class_data: list_data } =
            decoded.graph.node(*cards_node).unwrap()
        else {
            panic!("DeckCardLists.cards should be an ArrayList object");
        };
        let list_class = list_data
            .iter()
            .find(|data| {
                decoded.graph.class(data.class).unwrap().name == "java.util.ArrayList"
            })
            .unwrap();
        let CustomData::Value(card_node) = list_class.custom_data[1] else {
            panic!("ArrayList should contain one DeckCardInfo node");
        };
        let ValueNode::Object { class_data: card_data } = decoded.graph.node(card_node).unwrap()
        else {
            panic!("DeckCardInfo should be a Java object");
        };
        assert!(card_data.iter().any(|data| {
            decoded.graph.class(data.class).unwrap().name == "mage.cards.decks.DeckCardInfo"
        }));
    }

    #[test]
    fn builds_default_user_data_with_nested_priority_preferences() {
        let mut builder = InvocationBuilder::new();
        let user_data = builder.add_user_data(&MageUserData::default()).unwrap();
        let message = builder
            .build_mage_server_call_from_catalog(
                "connectSetUserData",
                &[
                    RpcArgument::String("player-session".into()),
                    RpcArgument::Existing(user_data),
                    RpcArgument::String("1.4.64-V1".into()),
                    RpcArgument::String("device-id".into()),
                ],
                "transport-session",
                &[],
            )
            .unwrap();
        let decoded = xmage_java_ser::decode_stream(
            &message.encode(DecodeLimits::default()).unwrap(),
            DecodeLimits::default(),
        )
        .unwrap();
        let request = decode_invocation_request(&decoded.graph, decoded.graph.roots()[0]).unwrap();
        let invocation = decode_name_based_invocation(
            &decoded.graph,
            request.argument.expect("connectSetUserData argument"),
        )
        .unwrap();
        assert_eq!(invocation.method_name, "connectSetUserData");
        assert_eq!(invocation.parameters.len(), 4);
        let user_data_node = invocation.parameters[1].unwrap();
        let Some(ValueNode::Object { class_data }) = decoded.graph.node(user_data_node) else {
            panic!("UserData should be a Java object");
        };
        let user_data = class_data
            .iter()
            .find(|data| {
                decoded.graph.class(data.class).unwrap().name == "mage.players.net.UserData"
            })
            .unwrap();
        let descriptor = decoded.graph.class(user_data.class).unwrap();
        assert_eq!(descriptor.serial_version_uid, 1);

        let field_index = |name: &str| -> usize {
            descriptor
                .fields
                .iter()
                .position(|value| value.name == name)
                .unwrap()
        };
        assert!(matches!(
            user_data.fields[field_index("groupId")],
            FieldValue::Primitive(PrimitiveValue::Int(2))
        ));
        assert!(matches!(
            user_data.fields[field_index("avatarId")],
            FieldValue::Primitive(PrimitiveValue::Int(0))
        ));
        assert!(matches!(
            user_data.fields[field_index("confirmEmptyManaPool")],
            FieldValue::Primitive(PrimitiveValue::Boolean(true))
        ));
        assert!(matches!(
            user_data.fields[field_index("manaPoolAutomatic")],
            FieldValue::Primitive(PrimitiveValue::Boolean(true))
        ));
        assert!(matches!(
            user_data.fields[field_index("autoOrderTrigger")],
            FieldValue::Primitive(PrimitiveValue::Boolean(true))
        ));
        assert!(matches!(
            &user_data.fields[field_index("userIdStr")],
            FieldValue::Reference(Some(node))
                if matches!(decoded.graph.node(*node), Some(ValueNode::String(value))
                    if value.try_to_string().as_deref() == Some(""))
        ));

        let skip_node = match &user_data.fields[field_index("userSkipPrioritySteps")] {
            FieldValue::Reference(Some(node)) => *node,
            _ => panic!("UserData.userSkipPrioritySteps should be a reference"),
        };
        let Some(ValueNode::Object {
            class_data: skip_data,
        }) = decoded.graph.node(skip_node)
        else {
            panic!("UserSkipPrioritySteps should be a Java object");
        };
        let skip = skip_data.last().unwrap();
        let skip_descriptor = decoded.graph.class(skip.class).unwrap();
        assert_eq!(
            skip_descriptor.name,
            "mage.players.net.UserSkipPrioritySteps"
        );
        let your_turn_index = skip_descriptor
            .fields
            .iter()
            .position(|field| field.name == "yourTurn")
            .unwrap();
        let opponent_turn_index = skip_descriptor
            .fields
            .iter()
            .position(|field| field.name == "opponentTurn")
            .unwrap();
        let your_turn_node = match skip.fields[your_turn_index] {
            FieldValue::Reference(Some(node)) => node,
            _ => panic!("yourTurn priority settings should be an object"),
        };
        let opponent_turn_node = match skip.fields[opponent_turn_index] {
            FieldValue::Reference(Some(node)) => node,
            _ => panic!("opponentTurn priority settings should be an object"),
        };
        for node in [your_turn_node, opponent_turn_node] {
            let Some(ValueNode::Object { class_data }) = decoded.graph.node(node) else {
                panic!("SkipPrioritySteps should be a Java object");
            };
            assert_eq!(
                decoded
                    .graph
                    .class(class_data.last().unwrap().class)
                    .unwrap()
                    .name,
                "mage.players.net.SkipPrioritySteps"
            );
        }
    }

    #[test]
    fn builds_stock_jboss_client_holder_lease_renewal_request() {
        let config = vec![
            ("maxNumThreadsOneway".into(), "10".into()),
            ("generalizeSocketException".into(), "true".into()),
            ("enableLease".into(), "true".into()),
            ("useClientConnectionIdentity".into(), "true".into()),
            ("writeTimeout".into(), "10000".into()),
            ("validatorPingTimeout".into(), "3000".into()),
            ("validatorPingPeriod".into(), "4000".into()),
            ("numberOfCallRetries".into(), "1".into()),
        ];
        let message = InvocationBuilder::new()
            .build_lease_ping_request(
                "invoker-session",
                "lease-pinger",
                1_735_000_000_123,
                "callback-session",
                5_000,
                &config,
            )
            .unwrap();
        let decoded = xmage_java_ser::decode_stream(
            &message.encode(DecodeLimits::default()).unwrap(),
            DecodeLimits::default(),
        )
        .unwrap();
        let request = decode_invocation_request(&decoded.graph, decoded.graph.roots()[0]).unwrap();

        assert_eq!(request.session_id.as_deref(), Some("invoker-session"));
        assert!(request.subsystem.is_none());
        assert!(request.return_payload.is_none());
        let Some(ValueNode::String(argument)) =
            decoded.graph.node(request.argument.expect("lease arg"))
        else {
            panic!("lease ping arg should be a direct Java String");
        };
        assert_eq!(argument.try_to_string().as_deref(), Some("$PING$"));

        let payload_entries = string_map_entries(
            &decoded.graph,
            request.request_payload.expect("lease requestPayload"),
        );
        let payload = payload_entries
            .iter()
            .map(|(key, node)| (key.as_str(), *node))
            .collect::<HashMap<_, _>>();
        let pinger = payload["leasePingerId"];
        let timestamp = payload["timeStamp"];
        let holders = payload["ClientHolderKey"];

        assert!(matches!(
            decoded.graph.node(pinger),
            Some(ValueNode::String(value))
                if value.try_to_string().as_deref() == Some("lease-pinger")
        ));
        assert!(matches!(
            decoded.graph.node(timestamp),
            Some(ValueNode::String(value))
                if value.try_to_string().as_deref() == Some("1735000000123")
        ));

        let holder_entries = string_map_entries(&decoded.graph, holders);
        assert_eq!(holder_entries.len(), 1);
        assert_eq!(holder_entries[0].0, "callback-session");
        let holder_node = holder_entries[0].1;
        let Some(ValueNode::Object { class_data }) = decoded.graph.node(holder_node) else {
            panic!("ClientHolder should be a Java object");
        };
        let holder_data = class_data.last().unwrap();
        let holder_descriptor = decoded.graph.class(holder_data.class).unwrap();
        assert_eq!(holder_descriptor.name, CLIENT_HOLDER);
        assert_eq!(holder_descriptor.serial_version_uid, -8790816357236262756);
        assert_eq!(
            holder_descriptor
                .fields
                .iter()
                .map(|field| field.name.as_str())
                .collect::<Vec<_>>(),
            ["leasePeriod", "config", "sessionId"]
        );
        assert!(matches!(
            holder_data.fields[0],
            FieldValue::Primitive(PrimitiveValue::Long(5_000))
        ));
        let config_node = match holder_data.fields[1] {
            FieldValue::Reference(Some(node)) => node,
            _ => panic!("ClientHolder.config should reference a map"),
        };
        assert!(matches!(
            holder_data.fields[2],
            FieldValue::Reference(Some(node))
                if matches!(decoded.graph.node(node), Some(ValueNode::String(value))
                    if value.try_to_string().as_deref() == Some("callback-session"))
        ));
        let config_entries = string_map_entries(&decoded.graph, config_node);
        assert_eq!(config_entries.len(), config.len());
        for (key, value_node) in config_entries {
            let expected = config
                .iter()
                .find(|(entry_key, _)| entry_key == &key)
                .unwrap();
            assert!(matches!(
                decoded.graph.node(value_node),
                Some(ValueNode::String(value))
                    if value.try_to_string().as_deref() == Some(expected.1.as_str())
            ));
        }
    }

    #[test]
    fn builds_both_jboss_lease_disconnect_requests_with_distinct_holder_shapes() {
        let config = vec![
            ("enableLease".into(), "true".into()),
            ("writeTimeout".into(), "10000".into()),
        ];
        let holder_message = InvocationBuilder::new()
            .build_callback_holder_disconnect_request(
                "invoker-session",
                "callback-session",
                5_000,
                &config,
            )
            .unwrap();
        let decoded = xmage_java_ser::decode_stream(
            &holder_message.encode(DecodeLimits::default()).unwrap(),
            DecodeLimits::default(),
        )
        .unwrap();
        let request = decode_invocation_request(&decoded.graph, decoded.graph.roots()[0]).unwrap();
        assert_eq!(request.session_id.as_deref(), Some("invoker-session"));
        assert!(request.return_payload.is_none());
        let Some(ValueNode::String(argument)) = decoded
            .graph
            .node(request.argument.expect("disconnect argument"))
        else {
            panic!("disconnect argument should be a direct Java String");
        };
        assert_eq!(argument.try_to_string().as_deref(), Some("$DISCONNECT$"));

        let entries = string_map_entries(&decoded.graph, request.request_payload.unwrap());
        let payload = entries
            .iter()
            .map(|(key, node)| (key.as_str(), *node))
            .collect::<HashMap<_, _>>();
        assert!(matches!(
            decoded.graph.node(payload["timeout"]),
            Some(ValueNode::String(value))
                if value.try_to_string().as_deref() == Some("30000")
        ));
        let Some(ValueNode::Object { class_data }) = decoded.graph.node(payload["ClientHolderKey"])
        else {
            panic!("first disconnect ClientHolderKey should be a direct object");
        };
        assert_eq!(
            decoded
                .graph
                .class(class_data.last().unwrap().class)
                .unwrap()
                .name,
            CLIENT_HOLDER
        );

        let lease_message = InvocationBuilder::new()
            .build_lease_disconnect_request("invoker-session")
            .unwrap();
        let lease_decoded = xmage_java_ser::decode_stream(
            &lease_message.encode(DecodeLimits::default()).unwrap(),
            DecodeLimits::default(),
        )
        .unwrap();
        let lease_request =
            decode_invocation_request(&lease_decoded.graph, lease_decoded.graph.roots()[0])
                .unwrap();
        assert_eq!(lease_request.session_id.as_deref(), Some("invoker-session"));
        assert!(lease_request.return_payload.is_none());
        let lease_entries =
            string_map_entries(&lease_decoded.graph, lease_request.request_payload.unwrap());
        assert_eq!(lease_entries.len(), 1);
        assert_eq!(lease_entries[0].0, "timeout");
        assert!(matches!(
            lease_decoded.graph.node(lease_entries[0].1),
            Some(ValueNode::String(value))
                if value.try_to_string().as_deref() == Some("30000")
        ));
    }

    #[test]
    fn builds_and_round_trips_a_mageserver_invocation_request() {
        let parameters = vec![
            RpcArgument::String("guest".into()),
            RpcArgument::String("session-token".into()),
        ];
        let signature = vec!["java.lang.String".to_owned(), "java.lang.String".to_owned()];
        let message = InvocationBuilder::new()
            .build_mage_server_call(
                "ping",
                &parameters,
                &signature,
                "transporter-session",
                &[
                    ("writeTimeout".into(), "10000".into()),
                    ("generalizeSocketException".into(), "true".into()),
                ],
            )
            .unwrap();

        let bytes = message.encode(DecodeLimits::default()).unwrap();
        let decoded = xmage_java_ser::decode_stream(&bytes, DecodeLimits::default()).unwrap();
        let request = decode_invocation_request(&decoded.graph, decoded.graph.roots()[0]).unwrap();

        assert_eq!(request.session_id.as_deref(), Some("transporter-session"));
        assert_eq!(
            request.subsystem.as_deref(),
            Some("MAGE.INTERFACES.MAGESERVER")
        );
        assert!(request.locator.is_none());

        let invocation =
            decode_name_based_invocation(&decoded.graph, request.argument.unwrap()).unwrap();
        assert_eq!(invocation.method_name, "ping");
        assert_eq!(invocation.signature, signature);
        assert_eq!(invocation.parameters.len(), 2);
        assert!(invocation.parameters.iter().all(Option::is_some));

        let Some(ValueNode::Object { class_data }) =
            decoded.graph.node(request.request_payload.unwrap())
        else {
            panic!("requestPayload should be a HashMap");
        };
        assert_eq!(class_data.last().unwrap().custom_data.len(), 5);
    }

    #[test]
    fn zero_argument_name_based_invocation_uses_null_parameter_array() {
        let message = InvocationBuilder::new()
            .build_mage_server_call("noArgs", &[], &[], "session", &[])
            .unwrap();
        let decoded = xmage_java_ser::decode_stream(
            &message.encode(DecodeLimits::default()).unwrap(),
            DecodeLimits::default(),
        )
        .unwrap();
        let request = decode_invocation_request(&decoded.graph, decoded.graph.roots()[0]).unwrap();
        let invocation = request.argument.unwrap();
        let (class_data, _) = class_data_for(&decoded.graph, invocation).unwrap();

        assert_eq!(
            reference_field(&decoded.graph, class_data, REMOTE_INVOCATION, "params"),
            Ok(None)
        );
    }

    #[test]
    fn builds_and_decodes_invoker_locator_from_pinned_descriptor() {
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
        let graph = builder.graph.finish().unwrap();

        let view = decode_invoker_locator(&graph, locator).unwrap();
        assert_eq!(view.protocol.as_deref(), Some("bisocket"));
        assert_eq!(view.host.as_deref(), Some("127.0.0.1"));
        assert_eq!(view.port, 4447);
        assert_eq!(view.path.as_deref(), Some(""));
        assert!(view.parameters.is_some());
    }

    #[test]
    fn builds_internal_secondary_locator_request_with_null_params() {
        let message = InvocationBuilder::new()
            .build_internal_invocation_request("getSecondaryInvokerLocator", &[], None, None, &[])
            .unwrap();
        let decoded = xmage_java_ser::decode_stream(
            &message.encode(DecodeLimits::default()).unwrap(),
            DecodeLimits::default(),
        )
        .unwrap();
        let request = decode_invocation_request(&decoded.graph, decoded.graph.roots()[0]).unwrap();
        assert!(request.session_id.is_none());
        assert!(request.subsystem.is_none());

        let invocation =
            decode_internal_invocation(&decoded.graph, request.argument.unwrap()).unwrap();
        assert_eq!(invocation.method_name, "getSecondaryInvokerLocator");
        assert!(invocation.parameters.is_empty());
    }

    #[test]
    fn builds_stock_add_listener_request_with_callback_locator_and_metadata() {
        let message = InvocationBuilder::new()
            .build_add_listener_request("listener-123", "192.0.2.10", 45678, "callback-session")
            .unwrap();
        let decoded = xmage_java_ser::decode_stream(
            &message.encode(DecodeLimits::default()).unwrap(),
            DecodeLimits::default(),
        )
        .unwrap();
        let request = decode_invocation_request(&decoded.graph, decoded.graph.roots()[0]).unwrap();
        assert_eq!(request.session_id.as_deref(), Some("callback-session"));
        assert_eq!(
            request.subsystem.as_deref(),
            Some(crate::CALLBACK_SUBSYSTEM)
        );

        let invocation =
            decode_internal_invocation(&decoded.graph, request.argument.unwrap()).unwrap();
        assert_eq!(invocation.method_name, "addListener");
        assert!(invocation.parameters.is_empty());

        let locator = decode_invoker_locator(&decoded.graph, request.locator.unwrap()).unwrap();
        assert_eq!(locator.protocol.as_deref(), Some("bisocket"));
        assert_eq!(locator.host.as_deref(), Some("192.0.2.10"));
        assert_eq!(locator.port, 45678);
        assert_eq!(locator.path.as_deref(), Some("callback"));
        assert!(locator.parameters.is_some());

        let Some(ValueNode::Object { class_data }) =
            decoded.graph.node(request.request_payload.unwrap())
        else {
            panic!("addListener requestPayload should be a HashMap");
        };
        assert_eq!(class_data.last().unwrap().custom_data.len(), 5);
    }

    #[test]
    fn builds_empty_callback_stream_open_request_after_add_listener() {
        let message = InvocationBuilder::new()
            .build_callback_stream_open_request("callback-session")
            .unwrap();
        let decoded = xmage_java_ser::decode_stream(
            &message.encode(DecodeLimits::default()).unwrap(),
            DecodeLimits::default(),
        )
        .unwrap();
        let request = decode_invocation_request(&decoded.graph, decoded.graph.roots()[0]).unwrap();
        assert_eq!(request.session_id.as_deref(), Some("callback-session"));
        assert_eq!(
            request.subsystem.as_deref(),
            Some(crate::CALLBACK_SUBSYSTEM)
        );
        assert!(request.argument.is_none());
        assert!(request.locator.is_none());
    }

    #[test]
    fn builds_direct_string_ping_request_for_lease_bootstrap() {
        let message = InvocationBuilder::new()
            .build_string_argument_request(
                "$PING$",
                Some("lease-session"),
                None,
                &[
                    ("leasePingerId".into(), "lease-id".into()),
                    ("timeStamp".into(), "123456789".into()),
                    ("timeout".into(), "30000".into()),
                ],
            )
            .unwrap();
        let decoded = xmage_java_ser::decode_stream(
            &message.encode(DecodeLimits::default()).unwrap(),
            DecodeLimits::default(),
        )
        .unwrap();
        let request = decode_invocation_request(&decoded.graph, decoded.graph.roots()[0]).unwrap();
        assert_eq!(request.session_id.as_deref(), Some("lease-session"));
        assert!(request.subsystem.is_none());
        let Some(ValueNode::String(argument)) = decoded.graph.node(request.argument.unwrap())
        else {
            panic!("lease bootstrap arg should be the direct Java String $PING$");
        };
        assert_eq!(argument, &JavaString::from("$PING$"));
    }

    #[test]
    fn boxes_primitive_rpc_parameters_as_java_wrapper_objects() {
        let signature = vec!["boolean".into(), "int".into(), "long".into()];
        let message = InvocationBuilder::new()
            .build_mage_server_call(
                "test",
                &[
                    RpcArgument::Boolean(true),
                    RpcArgument::Integer(7),
                    RpcArgument::Long(9),
                ],
                &signature,
                "session",
                &[],
            )
            .unwrap();
        let bytes = message.encode(DecodeLimits::default()).unwrap();
        let decoded = xmage_java_ser::decode_stream(&bytes, DecodeLimits::default()).unwrap();
        let request = decode_invocation_request(&decoded.graph, decoded.graph.roots()[0]).unwrap();
        let invocation =
            decode_name_based_invocation(&decoded.graph, request.argument.unwrap()).unwrap();
        let names: Vec<_> = invocation
            .parameters
            .into_iter()
            .flatten()
            .map(|node| {
                let ValueNode::Object { class_data } = decoded.graph.node(node).unwrap() else {
                    panic!("primitive argument should be a wrapper object");
                };
                decoded
                    .graph
                    .class(class_data.last().unwrap().class)
                    .unwrap()
                    .name
                    .clone()
            })
            .collect();
        assert_eq!(
            names,
            ["java.lang.Boolean", "java.lang.Integer", "java.lang.Long"]
        );
    }

    #[test]
    fn builds_match_start_with_the_generated_mageserver_signature() {
        let message = InvocationBuilder::new()
            .build_mage_server_call_from_catalog(
                "matchStart",
                &[
                    RpcArgument::String("player-session".into()),
                    RpcArgument::Uuid(0x1234),
                    RpcArgument::Uuid(0x5678),
                ],
                "transport-session",
                &[],
            )
            .unwrap();
        let decoded = xmage_java_ser::decode_stream(
            &message.encode(DecodeLimits::default()).unwrap(),
            DecodeLimits::default(),
        )
        .unwrap();
        let request = decode_invocation_request(&decoded.graph, decoded.graph.roots()[0]).unwrap();
        let invocation = decode_name_based_invocation(
            &decoded.graph,
            request.argument.expect("matchStart argument"),
        )
        .unwrap();

        assert_eq!(invocation.method_name, "matchStart");
        assert_eq!(
            invocation.signature,
            ["java.lang.String", "java.util.UUID", "java.util.UUID"]
        );
        assert_eq!(invocation.parameters.len(), 3);
    }

    #[test]
    fn builds_match_quit_with_the_generated_mageserver_signature() {
        let message = InvocationBuilder::new()
            .build_mage_server_call_from_catalog(
                "matchQuit",
                &[
                    RpcArgument::Uuid(0x1234),
                    RpcArgument::String("player-session".into()),
                ],
                "transport-session",
                &[],
            )
            .unwrap();
        let decoded = xmage_java_ser::decode_stream(
            &message.encode(DecodeLimits::default()).unwrap(),
            DecodeLimits::default(),
        )
        .unwrap();
        let request = decode_invocation_request(&decoded.graph, decoded.graph.roots()[0]).unwrap();
        let invocation = decode_name_based_invocation(
            &decoded.graph,
            request.argument.expect("matchQuit argument"),
        )
        .unwrap();

        assert_eq!(invocation.method_name, "matchQuit");
        assert_eq!(
            invocation.signature,
            ["java.util.UUID", "java.lang.String"]
        );
        assert_eq!(invocation.parameters.len(), 2);
    }

    #[test]
    fn builds_ping_call_using_the_generated_mageserver_catalog() {
        let parameters = [
            RpcArgument::String("player".into()),
            RpcArgument::String("session".into()),
        ];
        let message = InvocationBuilder::new()
            .build_mage_server_call_from_catalog(
                "ping",
                &parameters,
                "transport-session",
                &[("writeTimeout".into(), "10000".into())],
            )
            .unwrap();

        let decoded = xmage_java_ser::decode_stream(
            &message.encode(DecodeLimits::default()).unwrap(),
            DecodeLimits::default(),
        )
        .unwrap();
        let request = decode_invocation_request(&decoded.graph, decoded.graph.roots()[0]).unwrap();
        let invocation =
            decode_name_based_invocation(&decoded.graph, request.argument.unwrap()).unwrap();

        assert_eq!(invocation.method_name, "ping");
        assert_eq!(
            invocation.signature,
            ["java.lang.String", "java.lang.String"]
        );
        assert_eq!(request.session_id.as_deref(), Some("transport-session"));
    }

    #[test]
    fn creates_connect_user_mage_version_with_generated_field_order() {
        let mut builder = InvocationBuilder::new();
        let version = builder
            .add_mage_version(1, 4, 64, "2026-12-27", "1.4.64-V1")
            .unwrap();
        let arguments = [
            RpcArgument::String("user".into()),
            RpcArgument::String("password".into()),
            RpcArgument::String("address".into()),
            RpcArgument::String("client-type".into()),
            RpcArgument::Existing(version),
            RpcArgument::String("client-version".into()),
        ];
        let message = builder
            .build_mage_server_call_from_catalog(
                "connectUser",
                &arguments,
                "transport-session",
                &[],
            )
            .unwrap();

        let decoded = xmage_java_ser::decode_stream(
            &message.encode(DecodeLimits::default()).unwrap(),
            DecodeLimits::default(),
        )
        .unwrap();
        let request = decode_invocation_request(&decoded.graph, decoded.graph.roots()[0]).unwrap();
        let invocation =
            decode_name_based_invocation(&decoded.graph, request.argument.unwrap()).unwrap();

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
        let version_node = invocation.parameters[4].unwrap();
        let Some(ValueNode::Object { class_data }) = decoded.graph.node(version_node) else {
            panic!("connectUser version parameter should be a MageVersion object");
        };
        let version_class = decoded
            .graph
            .class(class_data.last().unwrap().class)
            .unwrap();
        assert_eq!(version_class.name, "mage.utils.MageVersion");
        assert_eq!(version_class.fields.len(), 5);
        assert_eq!(
            version_class
                .fields
                .iter()
                .map(|field| field.name.as_str())
                .collect::<Vec<_>>(),
            ["major", "minor", "release", "buildTime", "releaseInfo"]
        );
    }

    #[test]
    fn initial_lease_ping_uses_explicit_empty_return_payload_map() {
        let message = InvocationBuilder::new()
            .build_string_argument_request(
                "$PING$",
                Some("lease-session"),
                None,
                &[("leasePingerId".into(), "lease-pinger".into())],
            )
            .unwrap();
        let decoded = xmage_java_ser::decode_stream(
            &message.encode(DecodeLimits::default()).unwrap(),
            DecodeLimits::default(),
        )
        .unwrap();
        let request = decode_invocation_request(&decoded.graph, decoded.graph.roots()[0]).unwrap();
        assert!(request.argument.is_some());
        assert!(request.request_payload.is_some());
        let Some(ValueNode::Object { class_data }) =
            decoded.graph.node(request.return_payload.unwrap())
        else {
            panic!("returnPayload should be a HashMap");
        };
        assert_eq!(
            class_data.last().unwrap().custom_data,
            [CustomData::Block(vec![0, 0, 0, 16, 0, 0, 0, 0])]
        );
    }

    #[test]
    fn explicit_invocation_builder_accepts_enum_argument_signatures() {
        let parameters = [
            RpcArgument::Uuid(0x1234),
            RpcArgument::Uuid(0x5678),
            RpcArgument::String("player-session".into()),
            RpcArgument::Enum {
                class_name: "mage.constants.ManaType".into(),
                constant: "GREEN".into(),
            },
        ];
        let signature = vec![
            "java.util.UUID".to_owned(),
            "java.util.UUID".to_owned(),
            "java.lang.String".to_owned(),
            "mage.constants.ManaType".to_owned(),
        ];
        let message = InvocationBuilder::new()
            .build_mage_server_call(
                "sendPlayerManaType",
                &parameters,
                &signature,
                "transport-session",
                &[],
            )
            .unwrap();
        let decoded = xmage_java_ser::decode_stream(
            &message.encode(DecodeLimits::default()).unwrap(),
            DecodeLimits::default(),
        )
        .unwrap();
        let request = decode_invocation_request(&decoded.graph, decoded.graph.roots()[0]).unwrap();
        let invocation = decode_name_based_invocation(
            &decoded.graph,
            request.argument.expect("sendPlayerManaType argument"),
        )
        .unwrap();
        assert_eq!(invocation.signature, signature);
        let enum_node = invocation.parameters[3].expect("ManaType argument");
        let Some(ValueNode::Enum { class, constant }) = decoded.graph.node(enum_node) else {
            panic!("ManaType must be encoded as a Java enum");
        };
        assert_eq!(
            decoded.graph.class(*class).unwrap().name,
            "mage.constants.ManaType"
        );
        assert_eq!(constant.try_to_string().as_deref(), Some("GREEN"));
    }

    #[test]
    fn serializes_schema_validated_mana_type_enum_arguments() {
        let message = InvocationBuilder::new()
            .build_mage_server_call_from_catalog(
                "sendPlayerManaType",
                &[
                    RpcArgument::Uuid(0x1234),
                    RpcArgument::Uuid(0x5678),
                    RpcArgument::String("player-session".into()),
                    RpcArgument::Enum {
                        class_name: "mage.constants.ManaType".into(),
                        constant: "BLUE".into(),
                    },
                ],
                "transport-session",
                &[],
            )
            .unwrap();
        let decoded = xmage_java_ser::decode_stream(
            &message.encode(DecodeLimits::default()).unwrap(),
            DecodeLimits::default(),
        )
        .unwrap();
        let request = decode_invocation_request(&decoded.graph, decoded.graph.roots()[0]).unwrap();
        let invocation = decode_name_based_invocation(
            &decoded.graph,
            request.argument.expect("sendPlayerManaType argument"),
        )
        .unwrap();
        assert_eq!(invocation.method_name, "sendPlayerManaType");
        assert_eq!(
            invocation.signature,
            [
                "java.util.UUID",
                "java.util.UUID",
                "java.lang.String",
                "mage.constants.ManaType"
            ]
        );
        let enum_node = invocation.parameters[3].expect("ManaType argument");
        let Some(ValueNode::Enum { class, constant }) = decoded.graph.node(enum_node) else {
            panic!("ManaType must serialize as a Java enum, not a String");
        };
        assert_eq!(
            decoded.graph.class(*class).unwrap().name,
            "mage.constants.ManaType"
        );
        assert_eq!(constant.try_to_string().as_deref(), Some("BLUE"));
    }

    #[test]
    fn rejects_unknown_java_enum_constants_before_serialization() {
        let result = InvocationBuilder::new().add_enum("mage.constants.ManaType", "ULTRAVIOLET");
        assert!(matches!(result, Err(WireError::InvalidEnumConstant { .. })));
    }

    #[test]
    fn catalog_rejects_unknown_methods_and_wrong_rpc_types() {
        let unknown = InvocationBuilder::new().build_mage_server_call_from_catalog(
            "notAnXMageMethod",
            &[],
            "session",
            &[],
        );
        assert!(matches!(unknown, Err(WireError::UnknownServerMethod(_))));

        let mismatch = InvocationBuilder::new().build_mage_server_call_from_catalog(
            "ping",
            &[
                RpcArgument::Integer(5),
                RpcArgument::String("session".into()),
            ],
            "session",
            &[],
        );
        assert!(matches!(
            mismatch,
            Err(WireError::ArgumentTypeMismatch { index: 0, .. })
        ));
    }

    #[test]
    fn rejects_argument_count_and_type_mismatches() {
        assert!(matches!(
            InvocationBuilder::new().build_mage_server_call(
                "ping",
                &[RpcArgument::String("a".into())],
                &["java.lang.String".into(), "java.lang.String".into()],
                "session",
                &[],
            ),
            Err(WireError::InvalidArgumentCount { .. })
        ));
        assert!(matches!(
            InvocationBuilder::new().build_mage_server_call(
                "ping",
                &[RpcArgument::Integer(3)],
                &["java.lang.String".into()],
                "session",
                &[],
            ),
            Err(WireError::ArgumentTypeMismatch { .. })
        ));
    }
}
