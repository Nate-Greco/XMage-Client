//! Typed application-facing callback event classification and DTO projections.
//!
//! This layer deliberately keeps the original DecodedClientCallback, including
//! its Java object graph and wire bytes. The typed views project only stable,
//! schema-pinned top-level fields. Nested collections and DTOs remain NodeIds
//! into the retained graph so newer fields are never discarded or guessed.

use xmage_java_ser::{
    ArrayElements, CustomData, FieldValue, NodeId, ObjectGraph, PrimitiveValue, ValueNode,
};
use xmage_protocol::CallbackMethod;

use crate::callback::CallbackEnvelope;
use crate::callback_decode::DecodedClientCallback;

/// User-visible category for one callback. GAME_UPDATE and
/// GAME_UPDATE_AND_INFORM intentionally have different variants.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum ClientEventKind {
    Message(MessageEventKind),
    TableChange(TableChangeEventKind),
    Update(UpdateEventKind),
    Prompt(PromptEventKind),
    ClientLocal(ClientLocalEventKind),
    KnownUnprojected(CallbackMethod),
    Unknown,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum MessageEventKind {
    Chat,
    UserMessage,
    ServerMessage,
    PersonalGameInformation,
    GameError,
    ViewLimitedDeck,
    ViewSideboard,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum TableChangeEventKind {
    JoinedTable,
    StartTournament,
    TournamentInit,
    TournamentOver,
    StartDraft,
    Sideboard,
    Construct,
    DraftOver,
    DraftInit,
    DraftPick,
    ShowTournament,
    WatchGame,
    StartGame,
    GameInit,
    GameOver,
    EndGameInfo,
    ReplayGame,
    ReplayInit,
    ReplayDone,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum UpdateEventKind {
    Tournament,
    Draft,
    GameSnapshot,
    GameSnapshotWithInform,
    ReplaySnapshot,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum PromptEventKind {
    UserRequest,
    Target,
    ChooseAbility,
    ChoosePile,
    ChooseChoice,
    Ask,
    Select,
    PlayMana,
    PlayXMana,
    GetAmount,
    GetMultiAmount,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum ClientLocalEventKind {
    RedrawGameGui,
}

/// One callback plus a stable typed view of its top-level payload.
/// All NodeIds in payload views refer to callback().payload_graph.
#[derive(Clone, Debug)]
pub struct ClientEvent {
    kind: ClientEventKind,
    payload: TypedCallbackPayload,
    callback: DecodedClientCallback,
}

impl ClientEvent {
    pub fn from_callback(callback: DecodedClientCallback) -> Self {
        let kind = classify_callback(callback.envelope.known_method());
        let payload = project_payload(
            callback.envelope.known_method(),
            &callback.payload_graph,
            callback.payload_node,
        );
        Self {
            kind,
            payload,
            callback,
        }
    }

    pub fn kind(&self) -> ClientEventKind {
        self.kind
    }

    pub fn payload(&self) -> &TypedCallbackPayload {
        &self.payload
    }

    pub fn callback(&self) -> &DecodedClientCallback {
        &self.callback
    }

    pub fn into_callback(self) -> DecodedClientCallback {
        self.callback
    }

    pub fn envelope(&self) -> &CallbackEnvelope {
        &self.callback.envelope
    }

    pub fn message_id(&self) -> i32 {
        self.callback.envelope.message_id()
    }
}

/// Typed top-level payload projections. Reference fields are retained as
/// NodeIds rather than recursively flattened, preserving access to unknown
/// nested DTO fields in the original graph.
#[derive(Clone, Debug, PartialEq)]
pub enum TypedCallbackPayload {
    None,
    Text(String),
    TextList(Vec<Option<String>>),
    ChatMessage(Box<ChatMessageView>),
    TableMessage(Box<TableClientMessageView>),
    DraftMessage(Box<DraftClientMessageView>),
    TournamentView(Box<TournamentViewSummary>),
    GameSnapshot(Box<GameSnapshotView>),
    GameMessage(Box<GameClientMessageView>),
    UserRequest(Box<UserRequestMessageView>),
    AbilityPicker(Box<AbilityPickerView>),
    GameEnd(Box<GameEndView>),
    Opaque {
        class_name: Option<String>,
        node: NodeId,
    },
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct ChatMessageView {
    pub username: Option<String>,
    pub message: Option<String>,
    pub turn_info: Option<String>,
    pub message_type: Option<String>,
    pub color: Option<String>,
    pub sound_to_play: Option<String>,
    /// java.util.Date node in the retained payload graph.
    pub time: Option<NodeId>,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct TableClientMessageView {
    pub flag: Option<bool>,
    pub time: Option<i32>,
    pub current_table_id: Option<NodeId>,
    pub deck: Option<NodeId>,
    pub deck_typed: Option<DeckViewProjection>,
    pub game_id: Option<NodeId>,
    pub parent_table_id: Option<NodeId>,
    pub player_id: Option<NodeId>,
    pub room_id: Option<NodeId>,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct DeckViewProjection {
    pub name: Option<String>,
    pub cards_node: Option<NodeId>,
    pub cards: Option<SimpleCardsViewProjection>,
    pub sideboard_node: Option<NodeId>,
    pub sideboard: Option<SimpleCardsViewProjection>,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct TournamentGameSummary {
    pub round_num: Option<i32>,
    pub game_id: Option<String>,
    pub game_id_node: Option<NodeId>,
    pub match_id: Option<String>,
    pub match_id_node: Option<NodeId>,
    pub players: Option<String>,
    pub result: Option<String>,
    pub state: Option<String>,
    pub table_id: Option<String>,
    pub table_id_node: Option<NodeId>,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct TournamentRoundSummary {
    pub games_node: Option<NodeId>,
    pub games: Option<Vec<Option<TournamentGameSummary>>>,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct TournamentPlayerSummary {
    pub points: Option<i32>,
    pub quit: Option<bool>,
    pub flag_name: Option<String>,
    pub history: Option<String>,
    pub name: Option<String>,
    pub results: Option<String>,
    pub state: Option<String>,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct TournamentViewSummary {
    pub construction_time: Option<i32>,
    pub watching_allowed: Option<bool>,
    pub end_time_node: Option<NodeId>,
    pub players_node: Option<NodeId>,
    pub players: Option<Vec<Option<TournamentPlayerSummary>>>,
    pub rounds_node: Option<NodeId>,
    pub rounds: Option<Vec<Option<TournamentRoundSummary>>>,
    pub running_info: Option<String>,
    pub server_time_node: Option<NodeId>,
    pub start_time_node: Option<NodeId>,
    pub step_start_time_node: Option<NodeId>,
    pub tournament_name: Option<String>,
    pub tournament_state: Option<String>,
    pub tournament_type: Option<String>,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct RoomUserSummary {
    pub constructed_rating: Option<i32>,
    pub general_rating: Option<i32>,
    pub limited_rating: Option<i32>,
    pub match_quit_ratio: Option<i32>,
    pub tourney_quit_ratio: Option<i32>,
    pub flag_name: Option<String>,
    pub info_games: Option<String>,
    pub info_ping: Option<String>,
    pub match_history: Option<String>,
    pub tourney_history: Option<String>,
    pub user_name: Option<String>,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct RoomUsersSummary {
    pub number_active_games: Option<i32>,
    pub number_game_threads: Option<i32>,
    pub number_max_games: Option<i32>,
    pub users_view_node: Option<NodeId>,
    pub users: Option<Vec<Option<RoomUserSummary>>>,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct LobbySeatSummary {
    pub player_id: Option<String>,
    pub player_id_node: Option<NodeId>,
    pub player_name: Option<String>,
    pub player_type: Option<String>,
    pub flag_name: Option<String>,
    pub history: Option<String>,
    pub general_rating: Option<i32>,
    pub limited_rating: Option<i32>,
    pub constructed_rating: Option<i32>,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct LobbyTableSummary {
    pub table_id: Option<String>,
    pub table_id_node: Option<NodeId>,
    pub table_name: Option<String>,
    pub table_state: Option<String>,
    pub table_state_text: Option<String>,
    pub game_type: Option<String>,
    pub deck_type: Option<String>,
    pub controller_name: Option<String>,
    pub additional_info_full: Option<String>,
    pub additional_info_short: Option<String>,
    pub create_time: Option<NodeId>,
    pub games: Option<NodeId>,
    pub games_uuids: Option<Vec<Option<String>>>,
    pub minimum_rating: Option<String>,
    pub quit_ratio: Option<String>,
    pub seats_info: Option<String>,
    pub skill_level: Option<String>,
    pub is_tournament: Option<bool>,
    pub limited: Option<bool>,
    pub passworded: Option<bool>,
    pub rated: Option<bool>,
    pub spectators_allowed: Option<bool>,
    pub seats: Vec<Option<LobbySeatSummary>>,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct DraftClientMessageView {
    pub draft_pick_view: Option<NodeId>,
    pub draft_view: Option<NodeId>,
    pub draft_pick_view_typed: Option<DraftPickView>,
    pub draft_view_typed: Option<DraftView>,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct DraftView {
    pub booster_num: Option<i32>,
    pub card_num: Option<i32>,
    pub is_cube: Option<bool>,
    pub players: Option<Vec<Option<String>>>,
    pub set_codes: Option<Vec<Option<String>>>,
    pub set_names: Option<Vec<Option<String>>>,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct SimpleCardViewProjection {
    pub game_object: Option<bool>,
    pub is_choosable: Option<bool>,
    pub is_selected: Option<bool>,
    pub uses_various_art: Option<bool>,
    pub card_number: Option<String>,
    pub expansion_set_code: Option<String>,
    pub id: Option<NodeId>,
    pub id_uuid: Option<String>,
    pub playable_stats: Option<NodeId>,
    pub playable_stats_typed: Option<PlayableObjectStatsProjection>,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct SimpleCardMapEntryView {
    pub key_node: Option<NodeId>,
    pub key_uuid: Option<String>,
    pub card_node: Option<NodeId>,
    pub card: Option<SimpleCardViewProjection>,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct SimpleCardsViewProjection {
    pub entries: Vec<SimpleCardMapEntryView>,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct DraftPickSuggestView {
    pub rank: Option<i32>,
    pub card_id: Option<NodeId>,
    pub card_id_uuid: Option<String>,
    pub info: Option<String>,
    pub source: Option<String>,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct DraftPickView {
    pub picking: Option<bool>,
    pub timeout: Option<i32>,
    pub booster: Option<NodeId>,
    pub booster_typed: Option<SimpleCardsViewProjection>,
    pub pick_suggests: Option<NodeId>,
    pub pick_suggests_typed: Option<Vec<Option<DraftPickSuggestView>>>,
    pub picks: Option<NodeId>,
    pub picks_typed: Option<SimpleCardsViewProjection>,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct AbilitySourceCardProjection {
    pub node: NodeId,
    pub class_name: Option<String>,
    pub id: Option<NodeId>,
    pub id_uuid: Option<String>,
    pub name: Option<String>,
    pub display_name: Option<String>,
    pub image_file_name: Option<String>,
    pub face_down: Option<bool>,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct CardViewProjection {
    pub class_name: Option<String>,
    pub game_object: Option<bool>,
    pub is_choosable: Option<bool>,
    pub is_selected: Option<bool>,
    pub uses_various_art: Option<bool>,
    pub card_number: Option<String>,
    pub expansion_set_code: Option<String>,
    pub id: Option<NodeId>,
    pub playable_stats: Option<NodeId>,
    pub playable_stats_typed: Option<PlayableObjectStatsProjection>,
    pub can_attack: Option<bool>,
    pub can_block: Option<bool>,
    pub controlled_by_owner: Option<bool>,
    pub extra_deck_card: Option<bool>,
    pub face_down: Option<bool>,
    pub flip_card: Option<bool>,
    pub hide_info: Option<bool>,
    pub image_number: Option<i32>,
    pub in_viewer_only: Option<bool>,
    pub is_ability: Option<bool>,
    pub is_double_faced_card: Option<bool>,
    pub is_split_card: Option<bool>,
    pub is_token: Option<bool>,
    pub mana_value: Option<i32>,
    pub original_is_copy: Option<bool>,
    pub paid: Option<bool>,
    pub rotate: Option<bool>,
    pub transformable: Option<bool>,
    pub transformed: Option<bool>,
    pub alternate_name: Option<String>,
    pub display_full_name: Option<String>,
    pub display_name: Option<String>,
    pub image_file_name: Option<String>,
    pub name: Option<String>,
    pub power: Option<String>,
    pub toughness: Option<String>,
    pub loyalty: Option<String>,
    pub defense: Option<String>,
    pub rules: Option<Vec<Option<String>>>,
    pub card_types: Option<Vec<Option<String>>>,
    pub super_types: Option<Vec<Option<String>>>,
    pub ability_type: Option<String>,
    pub zone: Option<String>,
    pub rarity: Option<String>,
    pub color: Option<NodeId>,
    pub second_card_face: Option<NodeId>,
    /// Complex Java DTOs remain addressable in the retained graph.
    pub ability: Option<NodeId>,
    pub art_rect: Option<NodeId>,
    pub banded_cards: Option<NodeId>,
    pub banded_card_uuids: Option<Vec<Option<String>>>,
    pub card_icons: Option<NodeId>,
    pub counters: Option<NodeId>,
    pub counters_typed: Option<Vec<Option<CounterView>>>,
    pub frame_color: Option<NodeId>,
    pub frame_style: Option<String>,
    pub left_split_costs_str: Option<Vec<Option<String>>>,
    pub left_split_name: Option<String>,
    pub left_split_rules: Option<Vec<Option<String>>>,
    pub left_split_type_line: Option<String>,
    pub mage_object_type: Option<String>,
    pub mana_cost_left: Option<Vec<Option<String>>>,
    pub mana_cost_right: Option<Vec<Option<String>>>,
    pub mana_cost_left_str: Option<Vec<Option<String>>>,
    pub mana_cost_right_str: Option<Vec<Option<String>>>,
    pub original_color_identity: Option<String>,
    pub original_power: Option<NodeId>,
    pub original_toughness: Option<NodeId>,
    pub paired_card: Option<NodeId>,
    pub paired_card_uuid: Option<String>,
    pub parent_id: Option<NodeId>,
    pub parent_id_uuid: Option<String>,
    pub right_split_costs_str: Option<Vec<Option<String>>>,
    pub right_split_name: Option<String>,
    pub right_split_rules: Option<Vec<Option<String>>>,
    pub right_split_spell_type: Option<String>,
    pub right_split_type_line: Option<String>,
    pub starting_defense: Option<String>,
    pub starting_loyalty: Option<String>,
    pub sub_types: Option<NodeId>,
    pub sub_types_typed: Option<SubTypesProjection>,
    pub targets: Option<NodeId>,
    pub target_uuids: Option<Vec<Option<String>>>,
    /// AbilityView and StackAbilityView keep their source card as a distinct
    /// object. Expose a shallow typed summary without recursively walking it.
    pub ability_source_card: Option<NodeId>,
    pub ability_source_card_typed: Option<AbilitySourceCardProjection>,
    pub ability_source_name: Option<String>,
    pub permanent: Option<PermanentViewProjection>,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct PermanentViewProjection {
    pub attached_controller_differs: Option<bool>,
    pub attached_to_permanent: Option<bool>,
    pub cloaked: Option<bool>,
    pub controlled: Option<bool>,
    pub copy: Option<bool>,
    pub damage: Option<i32>,
    pub disguised: Option<bool>,
    pub flipped: Option<bool>,
    pub manifested: Option<bool>,
    pub morphed: Option<bool>,
    pub mutated: Option<bool>,
    pub phased_in: Option<bool>,
    pub summoning_sickness: Option<bool>,
    pub tapped: Option<bool>,
    pub attached_to: Option<NodeId>,
    pub attached_to_uuid: Option<String>,
    pub attachments: Option<NodeId>,
    pub attachment_uuids: Option<Vec<Option<String>>>,
    /// Original node is retained even when its typed nested projection is unavailable.
    pub mutate_view: Option<NodeId>,
    pub mutate_view_typed: Option<MutateViewProjection>,
    pub original: Option<NodeId>,
    pub name_controller: Option<String>,
    pub name_owner: Option<String>,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct MutateViewProjection {
    pub id: Option<NodeId>,
    pub id_uuid: Option<String>,
    pub name: Option<String>,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct CardsViewProjection {
    pub entries: Vec<CardMapEntryView>,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct CardMapEntryView {
    /// Map key is normally a java.util.UUID. The original graph node is kept
    /// even when its Java shape is not recognized by this projection.
    pub key_node: Option<NodeId>,
    /// Canonical UUID text when the retained Java key has the expected shape.
    pub key_uuid: Option<String>,
    pub card_node: Option<NodeId>,
    pub card: Option<CardViewProjection>,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct CombatGroupView {
    pub is_blocked: Option<bool>,
    pub attackers: Option<NodeId>,
    pub attackers_cards: Option<CardsViewProjection>,
    pub blockers: Option<NodeId>,
    pub blockers_cards: Option<CardsViewProjection>,
    pub defender_id: Option<NodeId>,
    pub defender_id_uuid: Option<String>,
    pub defender_name: Option<String>,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct RevealedView {
    pub cards: Option<NodeId>,
    pub cards_view: Option<CardsViewProjection>,
    pub name: Option<String>,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct ExileView {
    pub id: Option<NodeId>,
    pub id_uuid: Option<String>,
    pub name: Option<String>,
    pub cards_view: Option<CardsViewProjection>,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct LookedAtView {
    pub cards: Option<NodeId>,
    pub cards_typed: Option<SimpleCardsViewProjection>,
    pub name: Option<String>,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct PlayableObjectRecordView {
    pub id: Option<NodeId>,
    pub id_uuid: Option<String>,
    pub value: Option<String>,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct PlayableObjectStatsProjection {
    pub basic_cast_abilities: Option<Vec<Option<PlayableObjectRecordView>>>,
    pub basic_mana_abilities: Option<Vec<Option<PlayableObjectRecordView>>>,
    pub basic_play_abilities: Option<Vec<Option<PlayableObjectRecordView>>>,
    pub other: Option<Vec<Option<PlayableObjectRecordView>>>,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct PlayableObjectMapEntryView {
    pub key_node: Option<NodeId>,
    pub key_uuid: Option<String>,
    pub stats_node: Option<NodeId>,
    pub stats: Option<PlayableObjectStatsProjection>,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct PlayableObjectsProjection {
    pub entries: Vec<PlayableObjectMapEntryView>,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct CounterView {
    pub count: Option<i32>,
    pub name: Option<String>,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct SubTypesProjection {
    pub is_all_creature_types: Option<bool>,
    pub is_all_nonbasic_land_types: Option<bool>,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct ManaPoolView {
    pub black: Option<i32>,
    pub blue: Option<i32>,
    pub colorless: Option<i32>,
    pub green: Option<i32>,
    pub red: Option<i32>,
    pub white: Option<i32>,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct SkipPriorityStepsProjection {
    pub before_combat: Option<bool>,
    pub draw: Option<bool>,
    pub end_of_combat: Option<bool>,
    pub end_of_turn: Option<bool>,
    pub main1: Option<bool>,
    pub main2: Option<bool>,
    pub upkeep: Option<bool>,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct UserSkipPriorityStepsProjection {
    pub stop_on_all_end_phases: Option<bool>,
    pub stop_on_all_main_phases: Option<bool>,
    pub stop_on_declare_attackers: Option<bool>,
    pub stop_on_declare_blockers_with_any_permanents: Option<bool>,
    pub stop_on_declare_blockers_with_zero_permanents: Option<bool>,
    pub stop_on_stack_new_objects: Option<bool>,
    pub opponent_turn: Option<SkipPriorityStepsProjection>,
    pub your_turn: Option<SkipPriorityStepsProjection>,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct RequestedHandPlayersEntryView {
    pub player_id: Option<String>,
    pub player_id_node: Option<NodeId>,
    pub requested_player_ids: Option<Vec<Option<String>>>,
    pub requested_player_ids_node: Option<NodeId>,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct UserDataProjection {
    pub allow_request_show_hand_cards: Option<bool>,
    pub ask_move_to_grave_order: Option<bool>,
    pub auto_order_trigger: Option<bool>,
    pub auto_target_level: Option<i32>,
    pub avatar_id: Option<i32>,
    pub confirm_empty_mana_pool: Option<bool>,
    pub constructed_rating: Option<i32>,
    pub general_rating: Option<i32>,
    pub group_id: Option<i32>,
    pub limited_rating: Option<i32>,
    pub match_quit_ratio: Option<i32>,
    pub tourney_quit_ratio: Option<i32>,
    pub flag_name: Option<String>,
    pub match_history: Option<String>,
    pub requested_hand_players: Option<NodeId>,
    pub requested_hand_players_typed: Option<Vec<RequestedHandPlayersEntryView>>,
    pub tourney_history: Option<String>,
    pub user_id_str: Option<String>,
    pub mana_pool_automatic: Option<bool>,
    pub mana_pool_automatic_restricted: Option<bool>,
    pub pass_priority_activation: Option<bool>,
    pub pass_priority_cast: Option<bool>,
    pub use_first_mana_ability: Option<bool>,
    pub use_same_settings_for_replacement_effects: Option<bool>,
    pub user_skip_priority_steps: Option<NodeId>,
    pub user_skip_priority_steps_typed: Option<UserSkipPriorityStepsProjection>,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct CommandObjectProjection {
    /// Original object node remains addressable for unsupported fields/types.
    pub node: NodeId,
    pub class_name: Option<String>,
    pub id: Option<NodeId>,
    pub id_uuid: Option<String>,
    pub name: Option<String>,
    pub expansion_set_code: Option<String>,
    pub image_file_name: Option<String>,
    pub image_number: Option<i32>,
    pub card_number: Option<String>,
    pub uses_various_art: Option<bool>,
    pub rules_node: Option<NodeId>,
    pub rules: Option<Vec<Option<String>>>,
    pub playable_stats_node: Option<NodeId>,
    pub playable_stats: Option<PlayableObjectStatsProjection>,
    /// CommanderView is a CardView; its full card projection is available here.
    pub card_view: Option<CardViewProjection>,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct PlayerView {
    pub buffer_time_left: Option<i32>,
    pub controlled: Option<bool>,
    pub hand_count: Option<i32>,
    pub has_left: Option<bool>,
    pub has_priority: Option<bool>,
    pub initiative: Option<bool>,
    pub is_active: Option<bool>,
    pub is_human: Option<bool>,
    pub library_count: Option<i32>,
    pub life: Option<i32>,
    pub monarch: Option<bool>,
    pub passed_all_turns: Option<bool>,
    pub passed_turn: Option<bool>,
    pub passed_until_end_of_turn: Option<bool>,
    pub passed_until_end_step_before_my_turn: Option<bool>,
    pub passed_until_next_main: Option<bool>,
    pub passed_until_stack_resolved: Option<bool>,
    pub priority_time_left_secs: Option<i32>,
    pub priority_time_saved_time_ms: Option<i64>,
    pub states_saved_size: Option<i32>,
    pub timer_active: Option<bool>,
    pub wins: Option<i32>,
    pub wins_needed: Option<i32>,
    pub name: Option<String>,
    pub player_id: Option<NodeId>,
    pub player_id_uuid: Option<String>,
    pub attachments: Option<NodeId>,
    pub attachments_uuids: Option<Vec<Option<String>>>,
    pub battlefield: Option<NodeId>,
    pub command_list: Option<NodeId>,
    pub counters: Option<NodeId>,
    pub designation_names: Option<NodeId>,
    pub designation_names_typed: Option<Vec<Option<String>>>,
    pub exile: Option<NodeId>,
    pub exile_cards: Option<CardsViewProjection>,
    pub graveyard: Option<NodeId>,
    pub helper_cards: Option<NodeId>,
    pub mana_pool: Option<NodeId>,
    pub sideboard: Option<NodeId>,
    pub top_card: Option<NodeId>,
    pub top_card_typed: Option<CardViewProjection>,
    pub battlefield_cards: Option<CardsViewProjection>,
    /// UUID-keyed battlefield map. Values are PermanentView objects, which
    /// inherit CardView but are not wrapped in a mage.view.CardsView.
    pub battlefield_permanents: Option<Vec<CardMapEntryView>>,
    pub graveyard_cards: Option<CardsViewProjection>,
    pub sideboard_cards: Option<CardsViewProjection>,
    pub command_list_objects: Option<Vec<Option<CommandObjectProjection>>>,
    pub helper_cards_view: Option<CardsViewProjection>,
    pub counters_typed: Option<Vec<Option<CounterView>>>,
    pub mana_pool_typed: Option<ManaPoolView>,
    pub user_data: Option<NodeId>,
    pub user_data_typed: Option<UserDataProjection>,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct MultiAmountMessageView {
    pub default_value: Option<i32>,
    pub max: Option<i32>,
    pub min: Option<i32>,
    pub message: Option<String>,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct NamedSimpleCardsEntryView {
    pub player_name_node: Option<NodeId>,
    pub player_name: Option<String>,
    pub cards_node: Option<NodeId>,
    pub cards: Option<SimpleCardsViewProjection>,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct NamedSimpleCardsMapProjection {
    pub entries: Vec<NamedSimpleCardsEntryView>,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct GameSnapshotView {
    pub buffer_time: Option<i32>,
    pub game_cycle: Option<i32>,
    pub priority_time: Option<i32>,
    pub rollback_turns_allowed: Option<bool>,
    pub special: Option<bool>,
    pub total_effects_count: Option<i32>,
    pub total_errors_count: Option<i32>,
    pub turn: Option<i32>,
    pub active_player_id: Option<NodeId>,
    pub active_player_name: Option<String>,
    pub can_play_objects: Option<NodeId>,
    pub can_play_objects_typed: Option<PlayableObjectsProjection>,
    pub combat: Option<NodeId>,
    pub combat_groups: Option<Vec<Option<CombatGroupView>>>,
    pub companion: Option<NodeId>,
    pub companion_views: Option<Vec<Option<RevealedView>>>,
    pub exiles: Option<NodeId>,
    pub exile_views: Option<Vec<Option<ExileView>>>,
    pub looked_at: Option<NodeId>,
    pub looked_at_views: Option<Vec<Option<LookedAtView>>>,
    pub my_hand: Option<NodeId>,
    pub my_hand_cards: Option<CardsViewProjection>,
    pub my_helper_emblems: Option<NodeId>,
    pub my_helper_emblems_cards: Option<CardsViewProjection>,
    pub my_player_id: Option<NodeId>,
    pub opponent_hands: Option<NodeId>,
    pub opponent_hands_typed: Option<NamedSimpleCardsMapProjection>,
    pub phase: Option<String>,
    pub players: Option<NodeId>,
    pub player_views: Option<Vec<Option<PlayerView>>>,
    pub priority_player_name: Option<String>,
    pub revealed: Option<NodeId>,
    pub revealed_cards: Option<CardsViewProjection>,
    pub revealed_views: Option<Vec<Option<RevealedView>>>,
    pub stack: Option<NodeId>,
    pub stack_cards: Option<CardsViewProjection>,
    pub step: Option<String>,
    pub watched_hands: Option<NodeId>,
    pub watched_hands_typed: Option<NamedSimpleCardsMapProjection>,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct OpaqueMapEntryView {
    pub key_node: Option<NodeId>,
    pub key_text: Option<String>,
    pub value_node: Option<NodeId>,
    pub value_class_name: Option<String>,
    /// Safe scalar views for common prompt-option values. The original node
    /// and runtime class remain available for everything else.
    pub value_string: Option<String>,
    pub value_boolean: Option<bool>,
    pub value_integer: Option<i32>,
    /// String members for map values that are serialized as Java collections.
    pub value_strings: Option<Vec<Option<String>>>,
    /// UUID members for prompt option values such as possibleTargets/chosenTargets.
    pub value_uuids: Option<Vec<Option<String>>>,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct ChoiceViewProjection {
    pub class_name: Option<String>,
    pub message: Option<String>,
    pub sub_message: Option<String>,
    pub required: Option<bool>,
    pub chosen_normal: Option<bool>,
    pub chosen_special: Option<bool>,
    pub choices_node: Option<NodeId>,
    pub choices: Option<Vec<Option<String>>>,
    pub key_choices_node: Option<NodeId>,
    pub key_choices: Option<Vec<OpaqueMapEntryView>>,
    pub search_enabled: Option<bool>,
    pub search_text: Option<String>,
    pub hint_type: Option<String>,
    pub special_enabled: Option<bool>,
    pub special_can_be_empty: Option<bool>,
    pub special_text: Option<String>,
    pub special_hint: Option<String>,
    pub mana_color_choice: Option<bool>,
    pub selected_choice: Option<String>,
    pub selected_choice_key: Option<String>,
    pub sort_data_node: Option<NodeId>,
    pub sort_data: Option<Vec<OpaqueMapEntryView>>,
    pub hint_data_node: Option<NodeId>,
    pub hint_data: Option<Vec<OpaqueMapEntryView>>,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct GameClientMessageView {
    pub flag: Option<bool>,
    pub max: Option<i32>,
    pub min: Option<i32>,
    pub cards_view1: Option<NodeId>,
    pub cards_view2: Option<NodeId>,
    /// Choice is a server-defined mage.choices.Choice implementation. Keep its
    /// node and concrete runtime class rather than guessing an interface schema.
    pub choice: Option<NodeId>,
    pub choice_class_name: Option<String>,
    pub choice_typed: Option<ChoiceViewProjection>,
    pub game_view: Option<NodeId>,
    pub game_view_typed: Option<GameSnapshotView>,
    pub message: Option<String>,
    pub messages: Option<NodeId>,
    pub multi_amount_messages: Option<Vec<Option<MultiAmountMessageView>>>,
    /// Raw options node plus lossless map entry references for prompt-specific
    /// serializable values whose concrete DTOs are not in the pinned schema.
    pub options: Option<NodeId>,
    pub options_entries: Option<Vec<OpaqueMapEntryView>>,
    pub targets: Option<NodeId>,
    pub target_value_class_names: Option<Vec<Option<String>>>,
    /// Canonical UUIDs for the target set when its serialized collection is recognized.
    pub target_ids: Option<Vec<Option<String>>>,
    pub cards_view1_typed: Option<CardsViewProjection>,
    pub cards_view2_typed: Option<CardsViewProjection>,
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct UserRequestMessageView {
    pub window_size_ratio: Option<f64>,
    pub button1_action: Option<String>,
    pub button1_text: Option<String>,
    pub button2_action: Option<String>,
    pub button2_text: Option<String>,
    pub button3_action: Option<String>,
    pub button3_text: Option<String>,
    pub game_id: Option<NodeId>,
    pub game_id_uuid: Option<String>,
    pub match_id: Option<NodeId>,
    pub match_id_uuid: Option<String>,
    pub message: Option<String>,
    pub related_user_id: Option<NodeId>,
    pub related_user_id_uuid: Option<String>,
    pub related_user_name: Option<String>,
    pub room_id: Option<NodeId>,
    pub room_id_uuid: Option<String>,
    pub table_id: Option<NodeId>,
    pub table_id_uuid: Option<String>,
    pub title: Option<String>,
    pub tournament_id: Option<NodeId>,
    pub tournament_id_uuid: Option<String>,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct AbilityChoiceView {
    pub id_node: Option<NodeId>,
    pub id_uuid: Option<String>,
    pub label_node: Option<NodeId>,
    pub label: Option<String>,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct AbilityPickerView {
    pub choices: Option<NodeId>,
    pub choices_typed: Option<Vec<AbilityChoiceView>>,
    pub game_view: Option<NodeId>,
    pub game_view_typed: Option<GameSnapshotView>,
    pub message: Option<String>,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct MatchViewProjection {
    pub is_tournament: Option<bool>,
    pub rated: Option<bool>,
    pub replay_available: Option<bool>,
    pub deck_type: Option<String>,
    pub end_time: Option<NodeId>,
    pub game_type: Option<String>,
    pub games: Option<NodeId>,
    pub games_uuids: Option<Vec<Option<String>>>,
    pub match_id: Option<NodeId>,
    pub match_id_uuid: Option<String>,
    pub match_name: Option<String>,
    pub players: Option<String>,
    pub result: Option<String>,
    pub start_time: Option<NodeId>,
    pub table_id: Option<NodeId>,
    pub table_id_uuid: Option<String>,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct GameEndView {
    pub loses: Option<i32>,
    pub wins: Option<i32>,
    pub wins_needed: Option<i32>,
    pub won: Option<bool>,
    pub additional_info: Option<String>,
    pub client_player: Option<NodeId>,
    pub client_player_typed: Option<PlayerView>,
    pub end_time: Option<NodeId>,
    pub game_info: Option<String>,
    pub match_info: Option<String>,
    pub match_view: Option<NodeId>,
    pub match_view_typed: Option<MatchViewProjection>,
    pub players: Option<NodeId>,
    pub players_typed: Option<Vec<Option<PlayerView>>>,
    pub start_time: Option<NodeId>,
}

pub fn classify_callback(method: Option<CallbackMethod>) -> ClientEventKind {
    match method {
        Some(CallbackMethod::ChatMessage) => ClientEventKind::Message(MessageEventKind::Chat),
        Some(CallbackMethod::ShowUserMessage) => {
            ClientEventKind::Message(MessageEventKind::UserMessage)
        }
        Some(CallbackMethod::ServerMessage) => {
            ClientEventKind::Message(MessageEventKind::ServerMessage)
        }
        Some(CallbackMethod::ViewLimitedDeck) => {
            ClientEventKind::Message(MessageEventKind::ViewLimitedDeck)
        }
        Some(CallbackMethod::ViewSideboard) => {
            ClientEventKind::Message(MessageEventKind::ViewSideboard)
        }
        Some(CallbackMethod::GameInformPersonal) => {
            ClientEventKind::Message(MessageEventKind::PersonalGameInformation)
        }
        Some(CallbackMethod::GameError) => ClientEventKind::Message(MessageEventKind::GameError),
        Some(CallbackMethod::JoinedTable) => {
            ClientEventKind::TableChange(TableChangeEventKind::JoinedTable)
        }
        Some(CallbackMethod::StartTournament) => {
            ClientEventKind::TableChange(TableChangeEventKind::StartTournament)
        }
        Some(CallbackMethod::TournamentInit) => {
            ClientEventKind::TableChange(TableChangeEventKind::TournamentInit)
        }
        Some(CallbackMethod::TournamentOver) => {
            ClientEventKind::TableChange(TableChangeEventKind::TournamentOver)
        }
        Some(CallbackMethod::StartDraft) => {
            ClientEventKind::TableChange(TableChangeEventKind::StartDraft)
        }
        Some(CallbackMethod::Sideboard) => {
            ClientEventKind::TableChange(TableChangeEventKind::Sideboard)
        }
        Some(CallbackMethod::Construct) => {
            ClientEventKind::TableChange(TableChangeEventKind::Construct)
        }
        Some(CallbackMethod::DraftOver) => {
            ClientEventKind::TableChange(TableChangeEventKind::DraftOver)
        }
        Some(CallbackMethod::DraftInit) => {
            ClientEventKind::TableChange(TableChangeEventKind::DraftInit)
        }
        Some(CallbackMethod::DraftPick) => {
            ClientEventKind::TableChange(TableChangeEventKind::DraftPick)
        }
        Some(CallbackMethod::ShowTournament) => {
            ClientEventKind::TableChange(TableChangeEventKind::ShowTournament)
        }
        Some(CallbackMethod::WatchGame) => {
            ClientEventKind::TableChange(TableChangeEventKind::WatchGame)
        }
        Some(CallbackMethod::StartGame) => {
            ClientEventKind::TableChange(TableChangeEventKind::StartGame)
        }
        Some(CallbackMethod::GameInit) => {
            ClientEventKind::TableChange(TableChangeEventKind::GameInit)
        }
        Some(CallbackMethod::GameOver) => {
            ClientEventKind::TableChange(TableChangeEventKind::GameOver)
        }
        Some(CallbackMethod::EndGameInfo) => {
            ClientEventKind::TableChange(TableChangeEventKind::EndGameInfo)
        }
        Some(CallbackMethod::ReplayGame) => {
            ClientEventKind::TableChange(TableChangeEventKind::ReplayGame)
        }
        Some(CallbackMethod::ReplayInit) => {
            ClientEventKind::TableChange(TableChangeEventKind::ReplayInit)
        }
        Some(CallbackMethod::ReplayDone) => {
            ClientEventKind::TableChange(TableChangeEventKind::ReplayDone)
        }
        Some(CallbackMethod::TournamentUpdate) => {
            ClientEventKind::Update(UpdateEventKind::Tournament)
        }
        Some(CallbackMethod::DraftUpdate) => ClientEventKind::Update(UpdateEventKind::Draft),
        Some(CallbackMethod::GameUpdate) => ClientEventKind::Update(UpdateEventKind::GameSnapshot),
        Some(CallbackMethod::GameUpdateAndInform) => {
            ClientEventKind::Update(UpdateEventKind::GameSnapshotWithInform)
        }
        Some(CallbackMethod::ReplayUpdate) => {
            ClientEventKind::Update(UpdateEventKind::ReplaySnapshot)
        }
        Some(CallbackMethod::UserRequestDialog) => {
            ClientEventKind::Prompt(PromptEventKind::UserRequest)
        }
        Some(CallbackMethod::GameTarget) => ClientEventKind::Prompt(PromptEventKind::Target),
        Some(CallbackMethod::GameChooseAbility) => {
            ClientEventKind::Prompt(PromptEventKind::ChooseAbility)
        }
        Some(CallbackMethod::GameChoosePile) => {
            ClientEventKind::Prompt(PromptEventKind::ChoosePile)
        }
        Some(CallbackMethod::GameChooseChoice) => {
            ClientEventKind::Prompt(PromptEventKind::ChooseChoice)
        }
        Some(CallbackMethod::GameAsk) => ClientEventKind::Prompt(PromptEventKind::Ask),
        Some(CallbackMethod::GameSelect) => ClientEventKind::Prompt(PromptEventKind::Select),
        Some(CallbackMethod::GamePlayMana) => ClientEventKind::Prompt(PromptEventKind::PlayMana),
        Some(CallbackMethod::GamePlayXmana) => ClientEventKind::Prompt(PromptEventKind::PlayXMana),
        Some(CallbackMethod::GameGetAmount) => ClientEventKind::Prompt(PromptEventKind::GetAmount),
        Some(CallbackMethod::GameGetMultiAmount) => {
            ClientEventKind::Prompt(PromptEventKind::GetMultiAmount)
        }
        Some(CallbackMethod::GameRedrawGui) => {
            ClientEventKind::ClientLocal(ClientLocalEventKind::RedrawGameGui)
        }
        None => ClientEventKind::Unknown,
    }
}

fn project_payload(
    method: Option<CallbackMethod>,
    graph: &ObjectGraph,
    node: Option<NodeId>,
) -> TypedCallbackPayload {
    let Some(node) = node else {
        return TypedCallbackPayload::None;
    };
    let Some(method) = method else {
        return opaque(graph, node);
    };

    match method {
        CallbackMethod::ChatMessage | CallbackMethod::ServerMessage => {
            project_chat_message(graph, node)
                .map(|view| TypedCallbackPayload::ChatMessage(Box::new(view)))
                .unwrap_or_else(|| opaque(graph, node))
        }
        CallbackMethod::ShowUserMessage => project_string_list(graph, node)
            .map(TypedCallbackPayload::TextList)
            .unwrap_or_else(|| opaque(graph, node)),
        CallbackMethod::JoinedTable
        | CallbackMethod::StartTournament
        | CallbackMethod::StartDraft
        | CallbackMethod::Sideboard
        | CallbackMethod::Construct
        | CallbackMethod::ShowTournament
        | CallbackMethod::WatchGame
        | CallbackMethod::StartGame
        | CallbackMethod::ViewLimitedDeck
        | CallbackMethod::ViewSideboard => project_table_message(graph, node)
            .map(|view| TypedCallbackPayload::TableMessage(Box::new(view)))
            .unwrap_or_else(|| opaque(graph, node)),
        CallbackMethod::DraftInit | CallbackMethod::DraftPick | CallbackMethod::DraftUpdate => {
            project_draft_message(graph, node)
                .map(|view| TypedCallbackPayload::DraftMessage(Box::new(view)))
                .unwrap_or_else(|| opaque(graph, node))
        }
        CallbackMethod::TournamentInit | CallbackMethod::TournamentUpdate => {
            project_tournament_view(graph, node)
                .map(|view| TypedCallbackPayload::TournamentView(Box::new(view)))
                .unwrap_or_else(|| opaque(graph, node))
        }
        CallbackMethod::TournamentOver => string_node(graph, node)
            .map(TypedCallbackPayload::Text)
            .unwrap_or_else(|| opaque(graph, node)),
        CallbackMethod::GameInit
        | CallbackMethod::GameUpdate
        | CallbackMethod::ReplayInit
        | CallbackMethod::ReplayUpdate => project_game_snapshot(graph, node)
            .map(|view| TypedCallbackPayload::GameSnapshot(Box::new(view)))
            .unwrap_or_else(|| opaque(graph, node)),
        CallbackMethod::GameUpdateAndInform
        | CallbackMethod::GameInformPersonal
        | CallbackMethod::GameTarget
        | CallbackMethod::GameChoosePile
        | CallbackMethod::GameChooseChoice
        | CallbackMethod::GameAsk
        | CallbackMethod::GameSelect
        | CallbackMethod::GamePlayMana
        | CallbackMethod::GamePlayXmana
        | CallbackMethod::GameGetAmount
        | CallbackMethod::GameGetMultiAmount
        | CallbackMethod::GameOver => project_game_message(graph, node)
            .map(|view| TypedCallbackPayload::GameMessage(Box::new(view)))
            .unwrap_or_else(|| opaque(graph, node)),
        CallbackMethod::UserRequestDialog => project_user_request(graph, node)
            .map(|view| TypedCallbackPayload::UserRequest(Box::new(view)))
            .unwrap_or_else(|| opaque(graph, node)),
        CallbackMethod::GameChooseAbility => project_ability_picker(graph, node)
            .map(|view| TypedCallbackPayload::AbilityPicker(Box::new(view)))
            .unwrap_or_else(|| opaque(graph, node)),
        CallbackMethod::EndGameInfo => project_game_end(graph, node)
            .map(|view| TypedCallbackPayload::GameEnd(Box::new(view)))
            .unwrap_or_else(|| opaque(graph, node)),
        CallbackMethod::GameError | CallbackMethod::ReplayDone => string_node(graph, node)
            .map(TypedCallbackPayload::Text)
            .unwrap_or_else(|| opaque(graph, node)),
        CallbackMethod::DraftOver
        | CallbackMethod::ReplayGame
        | CallbackMethod::GameRedrawGui => opaque(graph, node),
    }
}

fn project_chat_message(graph: &ObjectGraph, node: NodeId) -> Option<ChatMessageView> {
    const CLASS: &str = "mage.view.ChatMessage";
    if !is_class(graph, node, CLASS) {
        return None;
    }
    Some(ChatMessageView {
        username: string_field(graph, node, CLASS, "username"),
        message: string_field(graph, node, CLASS, "message"),
        turn_info: string_field(graph, node, CLASS, "turnInfo"),
        message_type: enum_field(graph, node, CLASS, "messageType"),
        color: enum_field(graph, node, CLASS, "color"),
        sound_to_play: enum_field(graph, node, CLASS, "soundToPlay"),
        time: reference_field(graph, node, CLASS, "time"),
    })
}

fn project_table_message(graph: &ObjectGraph, node: NodeId) -> Option<TableClientMessageView> {
    const CLASS: &str = "mage.view.TableClientMessage";
    if !is_class(graph, node, CLASS) {
        return None;
    }
    let deck = reference_field(graph, node, CLASS, "deck");
    Some(TableClientMessageView {
        flag: bool_field(graph, node, CLASS, "flag"),
        time: int_field(graph, node, CLASS, "time"),
        current_table_id: reference_field(graph, node, CLASS, "currentTableId"),
        deck,
        deck_typed: deck.and_then(|deck| project_deck_view(graph, deck)),
        game_id: reference_field(graph, node, CLASS, "gameId"),
        parent_table_id: reference_field(graph, node, CLASS, "parentTableId"),
        player_id: reference_field(graph, node, CLASS, "playerId"),
        room_id: reference_field(graph, node, CLASS, "roomId"),
    })
}

fn project_deck_view(graph: &ObjectGraph, node: NodeId) -> Option<DeckViewProjection> {
    const CLASS: &str = "mage.view.DeckView";
    if !is_class(graph, node, CLASS) {
        return None;
    }
    let cards = reference_field(graph, node, CLASS, "cards");
    let sideboard = reference_field(graph, node, CLASS, "sideboard");
    Some(DeckViewProjection {
        name: string_field(graph, node, CLASS, "name"),
        cards_node: cards,
        cards: cards.and_then(|cards| project_simple_cards_view(graph, cards)),
        sideboard_node: sideboard,
        sideboard: sideboard.and_then(|sideboard| project_simple_cards_view(graph, sideboard)),
    })
}

fn project_draft_message(graph: &ObjectGraph, node: NodeId) -> Option<DraftClientMessageView> {
    const CLASS: &str = "mage.view.DraftClientMessage";
    if !is_class(graph, node, CLASS) {
        return None;
    }
    let draft_pick_view = reference_field(graph, node, CLASS, "draftPickView");
    let draft_view = reference_field(graph, node, CLASS, "draftView");
    Some(DraftClientMessageView {
        draft_pick_view,
        draft_view,
        draft_pick_view_typed: draft_pick_view
            .and_then(|node| project_draft_pick_view(graph, node)),
        draft_view_typed: draft_view.and_then(|node| project_draft_view(graph, node)),
    })
}

fn project_draft_view(graph: &ObjectGraph, node: NodeId) -> Option<DraftView> {
    const CLASS: &str = "mage.view.DraftView";
    if !is_class(graph, node, CLASS) {
        return None;
    }
    Some(DraftView {
        booster_num: int_field(graph, node, CLASS, "boosterNum"),
        card_num: int_field(graph, node, CLASS, "cardNum"),
        is_cube: bool_field(graph, node, CLASS, "isCube"),
        players: reference_field(graph, node, CLASS, "players")
            .and_then(|players| project_string_list(graph, players)),
        set_codes: reference_field(graph, node, CLASS, "setCodes")
            .and_then(|codes| project_string_list(graph, codes)),
        set_names: reference_field(graph, node, CLASS, "setNames")
            .and_then(|names| project_string_list(graph, names)),
    })
}

fn project_simple_card_view(graph: &ObjectGraph, node: NodeId) -> Option<SimpleCardViewProjection> {
    const CLASS: &str = "mage.view.SimpleCardView";
    if !is_class(graph, node, CLASS) {
        return None;
    }
    let id = reference_field(graph, node, CLASS, "id");
    let playable_stats = reference_field(graph, node, CLASS, "playableStats");
    Some(SimpleCardViewProjection {
        game_object: bool_field(graph, node, CLASS, "gameObject"),
        is_choosable: bool_field(graph, node, CLASS, "isChoosable"),
        is_selected: bool_field(graph, node, CLASS, "isSelected"),
        uses_various_art: bool_field(graph, node, CLASS, "usesVariousArt"),
        card_number: string_field(graph, node, CLASS, "cardNumber"),
        expansion_set_code: string_field(graph, node, CLASS, "expansionSetCode"),
        id,
        id_uuid: id.and_then(|id| uuid_string_node(graph, id)),
        playable_stats,
        playable_stats_typed: playable_stats
            .and_then(|stats| project_playable_object_stats(graph, stats)),
    })
}

fn project_simple_cards_view(
    graph: &ObjectGraph,
    node: NodeId,
) -> Option<SimpleCardsViewProjection> {
    const CLASS: &str = "mage.view.SimpleCardsView";
    if !has_class_data(graph, node, CLASS) {
        return None;
    }
    let entries = project_map_entries(graph, node, |key_node, card_node| SimpleCardMapEntryView {
        key_uuid: key_node.and_then(|key| uuid_string_node(graph, key)),
        key_node,
        card: card_node.and_then(|card| project_simple_card_view(graph, card)),
        card_node,
    })?;
    Some(SimpleCardsViewProjection { entries })
}

fn project_draft_pick_suggest(graph: &ObjectGraph, node: NodeId) -> Option<DraftPickSuggestView> {
    const CLASS: &str = "mage.game.draft.DraftPickSuggest";
    if !is_class(graph, node, CLASS) {
        return None;
    }
    let card_id = reference_field(graph, node, CLASS, "cardId");
    Some(DraftPickSuggestView {
        rank: int_field(graph, node, CLASS, "rank"),
        card_id,
        card_id_uuid: card_id.and_then(|id| uuid_string_node(graph, id)),
        info: string_field(graph, node, CLASS, "info"),
        source: string_field(graph, node, CLASS, "source"),
    })
}

/// Project the pinned `MageServer.sendDraftCardPick` result.
pub fn project_draft_pick_view(graph: &ObjectGraph, node: NodeId) -> Option<DraftPickView> {
    const CLASS: &str = "mage.view.DraftPickView";
    if !is_class(graph, node, CLASS) {
        return None;
    }
    let booster = reference_field(graph, node, CLASS, "booster");
    let pick_suggests = reference_field(graph, node, CLASS, "pickSuggests");
    let picks = reference_field(graph, node, CLASS, "picks");
    Some(DraftPickView {
        picking: bool_field(graph, node, CLASS, "picking"),
        timeout: int_field(graph, node, CLASS, "timeout"),
        booster,
        booster_typed: booster.and_then(|items| project_simple_cards_view(graph, items)),
        pick_suggests,
        pick_suggests_typed: pick_suggests
            .and_then(|items| project_collection(graph, items, project_draft_pick_suggest)),
        picks,
        picks_typed: picks.and_then(|items| project_simple_cards_view(graph, items)),
    })
}

fn has_class_data(graph: &ObjectGraph, node: NodeId, expected_class: &str) -> bool {
    let Some(ValueNode::Object { class_data }) = graph.node(node) else {
        return false;
    };
    class_data.iter().any(|data| {
        graph
            .class(data.class)
            .is_some_and(|descriptor| descriptor.name == expected_class)
    })
}

fn project_map_entries<T>(
    graph: &ObjectGraph,
    node: NodeId,
    mut project: impl FnMut(Option<NodeId>, Option<NodeId>) -> T,
) -> Option<Vec<T>> {
    let ValueNode::Object { class_data } = graph.node(node)? else {
        return None;
    };
    let map_data = class_data.iter().find(|data| {
        graph
            .class(data.class)
            .is_some_and(|descriptor| descriptor.name == "java.util.HashMap")
    })?;
    let mut values = map_data.custom_data.iter().filter_map(|item| match item {
        CustomData::Block(_) => None,
        CustomData::Value(node) => Some(Some(*node)),
        CustomData::Null => Some(None),
    });

    // Materialize only the final projection and reject an unmatched trailing key.
    let mut entries = Vec::new();
    while let Some(key) = values.next() {
        let value = values.next()?;
        entries.push(project(key, value));
    }
    Some(entries)
}
fn project_uuid_string_map(graph: &ObjectGraph, node: NodeId) -> Option<Vec<AbilityChoiceView>> {
    project_map_entries(graph, node, |id_node, label_node| AbilityChoiceView {
        id_uuid: id_node.and_then(|id| uuid_string_node(graph, id)),
        id_node,
        label: label_node.and_then(|label| string_node(graph, label)),
        label_node,
    })
}

fn project_card_map_entries(graph: &ObjectGraph, node: NodeId) -> Option<Vec<CardMapEntryView>> {
    project_map_entries(graph, node, |key_node, card_node| CardMapEntryView {
        key_uuid: key_node.and_then(|key| uuid_string_node(graph, key)),
        key_node,
        card_node,
        card: card_node.and_then(|card| project_card_view(graph, card)),
    })
}

fn project_cards_view(graph: &ObjectGraph, node: NodeId) -> Option<CardsViewProjection> {
    const CLASS: &str = "mage.view.CardsView";
    if !has_class_data(graph, node, CLASS) {
        return None;
    }
    Some(CardsViewProjection {
        entries: project_card_map_entries(graph, node)?,
    })
}

fn project_mutate_view(graph: &ObjectGraph, node: NodeId) -> Option<MutateViewProjection> {
    const CLASS: &str = "mage.view.MutateView";
    if !has_class_data(graph, node, CLASS) {
        return None;
    }
    let id = reference_field(graph, node, CLASS, "id");
    Some(MutateViewProjection {
        id,
        id_uuid: id.and_then(|value| uuid_string_node(graph, value)),
        name: string_field(graph, node, CLASS, "name"),
    })
}

fn project_ability_source_card(
    graph: &ObjectGraph,
    node: NodeId,
) -> Option<AbilitySourceCardProjection> {
    const SIMPLE: &str = "mage.view.SimpleCardView";
    const CARD: &str = "mage.view.CardView";
    if !has_class_data(graph, node, CARD) {
        return None;
    }
    let id = reference_field(graph, node, SIMPLE, "id");
    Some(AbilitySourceCardProjection {
        node,
        class_name: class_name(graph, node),
        id,
        id_uuid: id.and_then(|value| uuid_string_node(graph, value)),
        name: string_field(graph, node, CARD, "name"),
        display_name: string_field(graph, node, CARD, "displayName"),
        image_file_name: string_field(graph, node, CARD, "imageFileName"),
        face_down: bool_field(graph, node, CARD, "faceDown"),
    })
}

fn project_sub_types(graph: &ObjectGraph, node: NodeId) -> Option<SubTypesProjection> {
    const CLASS: &str = "mage.util.SubTypes";
    if !is_class(graph, node, CLASS) {
        return None;
    }
    Some(SubTypesProjection {
        is_all_creature_types: bool_field(graph, node, CLASS, "isAllCreatureTypes"),
        is_all_nonbasic_land_types: bool_field(graph, node, CLASS, "isAllNonbasicLandTypes"),
    })
}

fn project_card_view(graph: &ObjectGraph, node: NodeId) -> Option<CardViewProjection> {
    const SIMPLE: &str = "mage.view.SimpleCardView";
    const CARD: &str = "mage.view.CardView";
    const PERMANENT: &str = "mage.view.PermanentView";
    if !has_class_data(graph, node, CARD) {
        return None;
    }

    let id = reference_field(graph, node, SIMPLE, "id");
    let playable_stats = reference_field(graph, node, SIMPLE, "playableStats");
    let rules = reference_field(graph, node, CARD, "rules");
    let card_types = reference_field(graph, node, CARD, "cardTypes");
    let super_types = reference_field(graph, node, CARD, "superTypes");
    let banded_cards = reference_field(graph, node, CARD, "bandedCards");
    let counters = reference_field(graph, node, CARD, "counters");
    let left_split_rules = reference_field(graph, node, CARD, "leftSplitRules");
    let mana_cost_left = reference_field(graph, node, CARD, "manaCostLeftStr");
    let mana_cost_right = reference_field(graph, node, CARD, "manaCostRightStr");
    let right_split_rules = reference_field(graph, node, CARD, "rightSplitRules");
    let targets = reference_field(graph, node, CARD, "targets");
    let sub_types = reference_field(graph, node, CARD, "subTypes");
    let paired_card = reference_field(graph, node, CARD, "pairedCard");
    let parent_id = reference_field(graph, node, CARD, "parentId");
    let ability_source_card = reference_field(
        graph,
        node,
        "mage.view.AbilityView",
        "sourceCard",
    )
    .or_else(|| {
        reference_field(
            graph,
            node,
            "mage.view.StackAbilityView",
            "sourceCard",
        )
    });
    let ability_source_card_typed =
        ability_source_card.and_then(|source| project_ability_source_card(graph, source));
    let ability_source_name =
        string_field(graph, node, "mage.view.AbilityView", "sourceName");
    let permanent = has_class_data(graph, node, PERMANENT).then(|| {
        let attached_to = reference_field(graph, node, PERMANENT, "attachedTo");
        let attachments = reference_field(graph, node, PERMANENT, "attachments");
        let mutate_view = reference_field(graph, node, PERMANENT, "mutateView");
        PermanentViewProjection {
            attached_controller_differs: bool_field(
                graph,
                node,
                PERMANENT,
                "attachedControllerDiffers",
            ),
            attached_to_permanent: bool_field(graph, node, PERMANENT, "attachedToPermanent"),
            cloaked: bool_field(graph, node, PERMANENT, "cloaked"),
            controlled: bool_field(graph, node, PERMANENT, "controlled"),
            copy: bool_field(graph, node, PERMANENT, "copy"),
            damage: int_field(graph, node, PERMANENT, "damage"),
            disguised: bool_field(graph, node, PERMANENT, "disguised"),
            flipped: bool_field(graph, node, PERMANENT, "flipped"),
            manifested: bool_field(graph, node, PERMANENT, "manifested"),
            morphed: bool_field(graph, node, PERMANENT, "morphed"),
            mutated: bool_field(graph, node, PERMANENT, "mutated"),
            phased_in: bool_field(graph, node, PERMANENT, "phasedIn"),
            summoning_sickness: bool_field(graph, node, PERMANENT, "summoningSickness"),
            tapped: bool_field(graph, node, PERMANENT, "tapped"),
            attached_to,
            attached_to_uuid: attached_to.and_then(|id| uuid_string_node(graph, id)),
            attachments,
            attachment_uuids: attachments.and_then(|items| project_uuid_collection(graph, items)),
            mutate_view,
            mutate_view_typed: mutate_view.and_then(|view| project_mutate_view(graph, view)),
            original: reference_field(graph, node, PERMANENT, "original"),
            name_controller: string_field(graph, node, PERMANENT, "nameController"),
            name_owner: string_field(graph, node, PERMANENT, "nameOwner"),
        }
    });

    Some(CardViewProjection {
        class_name: class_name(graph, node),
        game_object: bool_field(graph, node, SIMPLE, "gameObject"),
        is_choosable: bool_field(graph, node, SIMPLE, "isChoosable"),
        is_selected: bool_field(graph, node, SIMPLE, "isSelected"),
        uses_various_art: bool_field(graph, node, SIMPLE, "usesVariousArt"),
        card_number: string_field(graph, node, SIMPLE, "cardNumber"),
        expansion_set_code: string_field(graph, node, SIMPLE, "expansionSetCode"),
        id,
        playable_stats,
        playable_stats_typed: playable_stats
            .and_then(|stats| project_playable_object_stats(graph, stats)),
        can_attack: bool_field(graph, node, CARD, "canAttack"),
        can_block: bool_field(graph, node, CARD, "canBlock"),
        controlled_by_owner: bool_field(graph, node, CARD, "controlledByOwner"),
        extra_deck_card: bool_field(graph, node, CARD, "extraDeckCard"),
        face_down: bool_field(graph, node, CARD, "faceDown"),
        flip_card: bool_field(graph, node, CARD, "flipCard"),
        hide_info: bool_field(graph, node, CARD, "hideInfo"),
        image_number: int_field(graph, node, CARD, "imageNumber"),
        in_viewer_only: bool_field(graph, node, CARD, "inViewerOnly"),
        is_ability: bool_field(graph, node, CARD, "isAbility"),
        is_double_faced_card: bool_field(graph, node, CARD, "isDoubleFacedCard"),
        is_split_card: bool_field(graph, node, CARD, "isSplitCard"),
        is_token: bool_field(graph, node, CARD, "isToken"),
        mana_value: int_field(graph, node, CARD, "manaValue"),
        original_is_copy: bool_field(graph, node, CARD, "originalIsCopy"),
        paid: bool_field(graph, node, CARD, "paid"),
        rotate: bool_field(graph, node, CARD, "rotate"),
        transformable: bool_field(graph, node, CARD, "transformable"),
        transformed: bool_field(graph, node, CARD, "transformed"),
        alternate_name: string_field(graph, node, CARD, "alternateName"),
        display_full_name: string_field(graph, node, CARD, "displayFullName"),
        display_name: string_field(graph, node, CARD, "displayName"),
        image_file_name: string_field(graph, node, CARD, "imageFileName"),
        name: string_field(graph, node, CARD, "name"),
        power: string_field(graph, node, CARD, "power"),
        toughness: string_field(graph, node, CARD, "toughness"),
        loyalty: string_field(graph, node, CARD, "loyalty"),
        defense: string_field(graph, node, CARD, "defense"),
        rules: rules.and_then(|items| project_string_list(graph, items)),
        card_types: card_types.and_then(|items| project_enum_list(graph, items)),
        super_types: super_types.and_then(|items| project_enum_list(graph, items)),
        ability_type: enum_field(graph, node, CARD, "abilityType"),
        zone: enum_field(graph, node, CARD, "zone"),
        rarity: enum_field(graph, node, CARD, "rarity"),
        color: reference_field(graph, node, CARD, "color"),
        second_card_face: reference_field(graph, node, CARD, "secondCardFace"),
        ability: reference_field(graph, node, CARD, "ability"),
        art_rect: reference_field(graph, node, CARD, "artRect"),
        banded_cards,
        banded_card_uuids: banded_cards.and_then(|items| project_uuid_collection(graph, items)),
        card_icons: reference_field(graph, node, CARD, "cardIcons"),
        counters,
        counters_typed: counters.and_then(|items| project_collection(graph, items, project_counter_view)),
        frame_color: reference_field(graph, node, CARD, "frameColor"),
        frame_style: enum_field(graph, node, CARD, "frameStyle"),
        left_split_costs_str: reference_field(graph, node, CARD, "leftSplitCostsStr")
            .and_then(|items| project_string_list(graph, items)),
        left_split_name: string_field(graph, node, CARD, "leftSplitName"),
        left_split_rules: left_split_rules.and_then(|items| project_string_list(graph, items)),
        left_split_type_line: string_field(graph, node, CARD, "leftSplitTypeLine"),
        mage_object_type: enum_field(graph, node, CARD, "mageObjectType"),
        mana_cost_left: mana_cost_left.and_then(|items| project_string_list(graph, items)),
        mana_cost_right: mana_cost_right.and_then(|items| project_string_list(graph, items)),
        mana_cost_left_str: mana_cost_left.and_then(|items| project_string_list(graph, items)),
        mana_cost_right_str: mana_cost_right.and_then(|items| project_string_list(graph, items)),
        original_color_identity: string_field(graph, node, CARD, "originalColorIdentity"),
        original_power: reference_field(graph, node, CARD, "originalPower"),
        original_toughness: reference_field(graph, node, CARD, "originalToughness"),
        paired_card,
        paired_card_uuid: paired_card.and_then(|id| uuid_string_node(graph, id)),
        parent_id,
        parent_id_uuid: parent_id.and_then(|id| uuid_string_node(graph, id)),
        right_split_costs_str: reference_field(graph, node, CARD, "rightSplitCostsStr")
            .and_then(|items| project_string_list(graph, items)),
        right_split_name: string_field(graph, node, CARD, "rightSplitName"),
        right_split_rules: right_split_rules.and_then(|items| project_string_list(graph, items)),
        right_split_spell_type: string_field(graph, node, CARD, "rightSplitSpellType"),
        right_split_type_line: string_field(graph, node, CARD, "rightSplitTypeLine"),
        starting_defense: string_field(graph, node, CARD, "startingDefense"),
        starting_loyalty: string_field(graph, node, CARD, "startingLoyalty"),
        sub_types,
        sub_types_typed: sub_types.and_then(|types| project_sub_types(graph, types)),
        targets,
        target_uuids: targets.and_then(|items| project_uuid_collection(graph, items)),
        ability_source_card,
        ability_source_card_typed,
        ability_source_name,
        permanent,
    })
}

fn project_enum_list(graph: &ObjectGraph, node: NodeId) -> Option<Vec<Option<String>>> {
    collection_nodes(graph, node)?
        .map(|item| match item {
            None => Some(None),
            Some(node) => enum_node(graph, node).map(Some),
        })
        .collect()
}

fn project_uuid_collection(graph: &ObjectGraph, node: NodeId) -> Option<Vec<Option<String>>> {
    collection_nodes(graph, node)?
        .map(|item| match item {
            None => Some(None),
            Some(node) => uuid_string_node(graph, node).map(Some),
        })
        .collect()
}

fn enum_node(graph: &ObjectGraph, node: NodeId) -> Option<String> {
    match graph.node(node)? {
        ValueNode::Enum { constant, .. } | ValueNode::String(constant) => constant.try_to_string(),
        _ => None,
    }
}

fn project_playable_object_record(
    graph: &ObjectGraph,
    node: NodeId,
) -> Option<PlayableObjectRecordView> {
    const CLASS: &str = "mage.players.PlayableObjectRecord";
    if !is_class(graph, node, CLASS) {
        return None;
    }
    let id = reference_field(graph, node, CLASS, "id");
    Some(PlayableObjectRecordView {
        id,
        id_uuid: id.and_then(|value| uuid_string_node(graph, value)),
        value: string_field(graph, node, CLASS, "value"),
    })
}

fn project_playable_object_stats(
    graph: &ObjectGraph,
    node: NodeId,
) -> Option<PlayableObjectStatsProjection> {
    const CLASS: &str = "mage.players.PlayableObjectStats";
    if !is_class(graph, node, CLASS) {
        return None;
    }
    Some(PlayableObjectStatsProjection {
        basic_cast_abilities: reference_field(graph, node, CLASS, "basicCastAbilities")
            .and_then(|items| project_collection(graph, items, project_playable_object_record)),
        basic_mana_abilities: reference_field(graph, node, CLASS, "basicManaAbilities")
            .and_then(|items| project_collection(graph, items, project_playable_object_record)),
        basic_play_abilities: reference_field(graph, node, CLASS, "basicPlayAbilities")
            .and_then(|items| project_collection(graph, items, project_playable_object_record)),
        other: reference_field(graph, node, CLASS, "other")
            .and_then(|items| project_collection(graph, items, project_playable_object_record)),
    })
}

fn project_named_simple_cards_map(
    graph: &ObjectGraph,
    node: NodeId,
) -> Option<NamedSimpleCardsMapProjection> {
    let entries = project_map_entries(graph, node, |player_name_node, cards_node| {
        NamedSimpleCardsEntryView {
            player_name: player_name_node.and_then(|name| string_node(graph, name)),
            player_name_node,
            cards: cards_node.and_then(|cards| project_simple_cards_view(graph, cards)),
            cards_node,
        }
    })?;
    Some(NamedSimpleCardsMapProjection { entries })
}

fn project_playable_objects_list(
    graph: &ObjectGraph,
    node: NodeId,
) -> Option<PlayableObjectsProjection> {
    const CLASS: &str = "mage.players.PlayableObjectsList";
    if !is_class(graph, node, CLASS) {
        return None;
    }
    let objects = reference_field(graph, node, CLASS, "objects")?;
    let entries = project_map_entries(graph, objects, |key_node, stats_node| {
        PlayableObjectMapEntryView {
            key_uuid: key_node.and_then(|key| uuid_string_node(graph, key)),
            key_node,
            stats: stats_node.and_then(|stats| project_playable_object_stats(graph, stats)),
            stats_node,
        }
    })?;
    Some(PlayableObjectsProjection { entries })
}

fn project_counter_view(graph: &ObjectGraph, node: NodeId) -> Option<CounterView> {
    const CLASS: &str = "mage.view.CounterView";
    if !is_class(graph, node, CLASS) {
        return None;
    }
    Some(CounterView {
        count: int_field(graph, node, CLASS, "count"),
        name: string_field(graph, node, CLASS, "name"),
    })
}

fn project_mana_pool(graph: &ObjectGraph, node: NodeId) -> Option<ManaPoolView> {
    const CLASS: &str = "mage.view.ManaPoolView";
    if !is_class(graph, node, CLASS) {
        return None;
    }
    Some(ManaPoolView {
        black: int_field(graph, node, CLASS, "black"),
        blue: int_field(graph, node, CLASS, "blue"),
        colorless: int_field(graph, node, CLASS, "colorless"),
        green: int_field(graph, node, CLASS, "green"),
        red: int_field(graph, node, CLASS, "red"),
        white: int_field(graph, node, CLASS, "white"),
    })
}

fn project_skip_priority_steps(
    graph: &ObjectGraph,
    node: NodeId,
) -> Option<SkipPriorityStepsProjection> {
    const CLASS: &str = "mage.players.net.SkipPrioritySteps";
    if !is_class(graph, node, CLASS) {
        return None;
    }
    Some(SkipPriorityStepsProjection {
        before_combat: bool_field(graph, node, CLASS, "beforeCombat"),
        draw: bool_field(graph, node, CLASS, "draw"),
        end_of_combat: bool_field(graph, node, CLASS, "endOfCombat"),
        end_of_turn: bool_field(graph, node, CLASS, "endOfTurn"),
        main1: bool_field(graph, node, CLASS, "main1"),
        main2: bool_field(graph, node, CLASS, "main2"),
        upkeep: bool_field(graph, node, CLASS, "upkeep"),
    })
}

fn project_user_skip_priority_steps(
    graph: &ObjectGraph,
    node: NodeId,
) -> Option<UserSkipPriorityStepsProjection> {
    const CLASS: &str = "mage.players.net.UserSkipPrioritySteps";
    if !is_class(graph, node, CLASS) {
        return None;
    }
    let opponent_turn = reference_field(graph, node, CLASS, "opponentTurn");
    let your_turn = reference_field(graph, node, CLASS, "yourTurn");
    Some(UserSkipPriorityStepsProjection {
        stop_on_all_end_phases: bool_field(graph, node, CLASS, "stopOnAllEndPhases"),
        stop_on_all_main_phases: bool_field(graph, node, CLASS, "stopOnAllMainPhases"),
        stop_on_declare_attackers: bool_field(graph, node, CLASS, "stopOnDeclareAttackers"),
        stop_on_declare_blockers_with_any_permanents: bool_field(
            graph,
            node,
            CLASS,
            "stopOnDeclareBlockersWithAnyPermanents",
        ),
        stop_on_declare_blockers_with_zero_permanents: bool_field(
            graph,
            node,
            CLASS,
            "stopOnDeclareBlockersWithZeroPermanents",
        ),
        stop_on_stack_new_objects: bool_field(graph, node, CLASS, "stopOnStackNewObjects"),
        opponent_turn: opponent_turn.and_then(|steps| project_skip_priority_steps(graph, steps)),
        your_turn: your_turn.and_then(|steps| project_skip_priority_steps(graph, steps)),
    })
}

fn project_user_data(graph: &ObjectGraph, node: NodeId) -> Option<UserDataProjection> {
    const CLASS: &str = "mage.players.net.UserData";
    if !is_class(graph, node, CLASS) {
        return None;
    }
    let user_skip_priority_steps = reference_field(graph, node, CLASS, "userSkipPrioritySteps");
    let requested_hand_players = reference_field(graph, node, CLASS, "requestedHandPlayersList");
    Some(UserDataProjection {
        allow_request_show_hand_cards: bool_field(graph, node, CLASS, "allowRequestShowHandCards"),
        ask_move_to_grave_order: bool_field(graph, node, CLASS, "askMoveToGraveOrder"),
        auto_order_trigger: bool_field(graph, node, CLASS, "autoOrderTrigger"),
        auto_target_level: int_field(graph, node, CLASS, "autoTargetLevel"),
        avatar_id: int_field(graph, node, CLASS, "avatarId"),
        confirm_empty_mana_pool: bool_field(graph, node, CLASS, "confirmEmptyManaPool"),
        constructed_rating: int_field(graph, node, CLASS, "constructedRating"),
        general_rating: int_field(graph, node, CLASS, "generalRating"),
        group_id: int_field(graph, node, CLASS, "groupId"),
        limited_rating: int_field(graph, node, CLASS, "limitedRating"),
        match_quit_ratio: int_field(graph, node, CLASS, "matchQuitRatio"),
        tourney_quit_ratio: int_field(graph, node, CLASS, "tourneyQuitRatio"),
        flag_name: string_field(graph, node, CLASS, "flagName"),
        match_history: string_field(graph, node, CLASS, "matchHistory"),
        requested_hand_players,
        requested_hand_players_typed: requested_hand_players
            .and_then(|items| project_requested_hand_players(graph, items)),
        tourney_history: string_field(graph, node, CLASS, "tourneyHistory"),
        user_id_str: string_field(graph, node, CLASS, "userIdStr"),
        mana_pool_automatic: bool_field(graph, node, CLASS, "manaPoolAutomatic"),
        mana_pool_automatic_restricted: bool_field(
            graph,
            node,
            CLASS,
            "manaPoolAutomaticRestricted",
        ),
        pass_priority_activation: bool_field(graph, node, CLASS, "passPriorityActivation"),
        pass_priority_cast: bool_field(graph, node, CLASS, "passPriorityCast"),
        use_first_mana_ability: bool_field(graph, node, CLASS, "useFirstManaAbility"),
        use_same_settings_for_replacement_effects: bool_field(
            graph,
            node,
            CLASS,
            "useSameSettingsForReplacementEffects",
        ),
        user_skip_priority_steps,
        user_skip_priority_steps_typed: user_skip_priority_steps
            .and_then(|steps| project_user_skip_priority_steps(graph, steps)),
    })
}

fn project_requested_hand_players(
    graph: &ObjectGraph,
    node: NodeId,
) -> Option<Vec<RequestedHandPlayersEntryView>> {
    project_map_entries(graph, node, |player_id_node, requested_player_ids_node| {
        RequestedHandPlayersEntryView {
            player_id: player_id_node.and_then(|id| uuid_string_node(graph, id)),
            player_id_node,
            requested_player_ids: requested_player_ids_node
                .and_then(|items| project_uuid_collection(graph, items)),
            requested_player_ids_node,
        }
    })
}

fn project_player_view(graph: &ObjectGraph, node: NodeId) -> Option<PlayerView> {
    const CLASS: &str = "mage.view.PlayerView";
    if !is_class(graph, node, CLASS) {
        return None;
    }

    let player_id = reference_field(graph, node, CLASS, "playerId");
    let attachments = reference_field(graph, node, CLASS, "attachments");
    let battlefield = reference_field(graph, node, CLASS, "battlefield");
    let command_list = reference_field(graph, node, CLASS, "commandList");
    let counters = reference_field(graph, node, CLASS, "counters");
    let designation_names = reference_field(graph, node, CLASS, "designationNames");
    let exile = reference_field(graph, node, CLASS, "exile");
    let graveyard = reference_field(graph, node, CLASS, "graveyard");
    let helper_cards = reference_field(graph, node, CLASS, "helperCards");
    let mana_pool = reference_field(graph, node, CLASS, "manaPool");
    let sideboard = reference_field(graph, node, CLASS, "sideboard");
    let top_card = reference_field(graph, node, CLASS, "topCard");
    let user_data = reference_field(graph, node, CLASS, "userData");

    Some(PlayerView {
        buffer_time_left: int_field(graph, node, CLASS, "bufferTimeLeft"),
        controlled: bool_field(graph, node, CLASS, "controlled"),
        hand_count: int_field(graph, node, CLASS, "handCount"),
        has_left: bool_field(graph, node, CLASS, "hasLeft"),
        has_priority: bool_field(graph, node, CLASS, "hasPriority"),
        initiative: bool_field(graph, node, CLASS, "initiative"),
        is_active: bool_field(graph, node, CLASS, "isActive"),
        is_human: bool_field(graph, node, CLASS, "isHuman"),
        library_count: int_field(graph, node, CLASS, "libraryCount"),
        life: int_field(graph, node, CLASS, "life"),
        monarch: bool_field(graph, node, CLASS, "monarch"),
        passed_all_turns: bool_field(graph, node, CLASS, "passedAllTurns"),
        passed_turn: bool_field(graph, node, CLASS, "passedTurn"),
        passed_until_end_of_turn: bool_field(graph, node, CLASS, "passedUntilEndOfTurn"),
        passed_until_end_step_before_my_turn: bool_field(
            graph,
            node,
            CLASS,
            "passedUntilEndStepBeforeMyTurn",
        ),
        passed_until_next_main: bool_field(graph, node, CLASS, "passedUntilNextMain"),
        passed_until_stack_resolved: bool_field(graph, node, CLASS, "passedUntilStackResolved"),
        priority_time_left_secs: int_field(graph, node, CLASS, "priorityTimeLeftSecs"),
        priority_time_saved_time_ms: long_field(graph, node, CLASS, "priorityTimeSavedTimeMs"),
        states_saved_size: int_field(graph, node, CLASS, "statesSavedSize"),
        timer_active: bool_field(graph, node, CLASS, "timerActive"),
        wins: int_field(graph, node, CLASS, "wins"),
        wins_needed: int_field(graph, node, CLASS, "winsNeeded"),
        name: string_field(graph, node, CLASS, "name"),
        player_id,
        player_id_uuid: player_id.and_then(|id| uuid_string_node(graph, id)),
        attachments,
        attachments_uuids: attachments.and_then(|items| project_uuid_collection(graph, items)),
        battlefield,
        command_list,
        counters,
        designation_names,
        designation_names_typed: designation_names
            .and_then(|items| project_string_list(graph, items)),
        exile,
        exile_cards: exile.and_then(|cards| project_cards_view(graph, cards)),
        graveyard,
        helper_cards,
        mana_pool,
        sideboard,
        top_card,
        top_card_typed: top_card.and_then(|card| project_card_view(graph, card)),
        battlefield_cards: battlefield.and_then(|cards| project_cards_view(graph, cards)),
        battlefield_permanents: battlefield
            .and_then(|items| project_card_map_entries(graph, items)),
        graveyard_cards: graveyard.and_then(|cards| project_cards_view(graph, cards)),
        sideboard_cards: sideboard.and_then(|cards| project_cards_view(graph, cards)),
        command_list_objects: command_list
            .and_then(|items| project_collection(graph, items, project_command_object)),
        helper_cards_view: helper_cards.and_then(|cards| project_cards_view(graph, cards)),
        counters_typed: counters
            .and_then(|items| project_collection(graph, items, project_counter_view)),
        mana_pool_typed: mana_pool.and_then(|pool| project_mana_pool(graph, pool)),
        user_data,
        user_data_typed: user_data.and_then(|data| project_user_data(graph, data)),
    })
}

fn project_command_object(
    graph: &ObjectGraph,
    node: NodeId,
) -> Option<CommandObjectProjection> {
    const SIMPLE_CARD: &str = "mage.view.SimpleCardView";
    const CARD: &str = "mage.view.CardView";
    const COMMANDER: &str = "mage.view.CommanderView";

    let class_name = class_name(graph, node)?;
    let commander = class_name == COMMANDER;
    let known = commander
        || matches!(
            class_name.as_str(),
            "mage.view.EmblemView" | "mage.view.PlaneView" | "mage.view.DungeonView"
        );
    if !known {
        return Some(CommandObjectProjection {
            node,
            class_name: Some(class_name),
            id: None,
            id_uuid: None,
            name: None,
            expansion_set_code: None,
            image_file_name: None,
            image_number: None,
            card_number: None,
            uses_various_art: None,
            rules_node: None,
            rules: None,
            playable_stats_node: None,
            playable_stats: None,
            card_view: None,
        });
    }

    let identity_class = if commander { SIMPLE_CARD } else { class_name.as_str() };
    let detail_class = if commander { CARD } else { class_name.as_str() };
    let id = reference_field(graph, node, identity_class, "id");
    let rules_node = reference_field(graph, node, detail_class, "rules");
    let playable_stats_node = reference_field(graph, node, identity_class, "playableStats");
    Some(CommandObjectProjection {
        node,
        class_name: Some(class_name.clone()),
        id,
        id_uuid: id.and_then(|id| uuid_string_node(graph, id)),
        name: string_field(graph, node, detail_class, "name"),
        expansion_set_code: string_field(graph, node, identity_class, "expansionSetCode"),
        image_file_name: string_field(graph, node, detail_class, "imageFileName"),
        image_number: int_field(graph, node, detail_class, "imageNumber"),
        card_number: string_field(graph, node, identity_class, "cardNumber"),
        uses_various_art: bool_field(graph, node, identity_class, "usesVariousArt"),
        rules_node,
        rules: rules_node.and_then(|items| project_string_list(graph, items)),
        playable_stats_node,
        playable_stats: playable_stats_node
            .and_then(|stats| project_playable_object_stats(graph, stats)),
        card_view: commander.then(|| project_card_view(graph, node)).flatten(),
    })
}

fn project_multi_amount_message(
    graph: &ObjectGraph,
    node: NodeId,
) -> Option<MultiAmountMessageView> {
    const CLASS: &str = "mage.util.MultiAmountMessage";
    if !is_class(graph, node, CLASS) {
        return None;
    }
    Some(MultiAmountMessageView {
        default_value: int_field(graph, node, CLASS, "defaultValue"),
        max: int_field(graph, node, CLASS, "max"),
        min: int_field(graph, node, CLASS, "min"),
        message: string_field(graph, node, CLASS, "message"),
    })
}

fn project_collection<T>(
    graph: &ObjectGraph,
    node: NodeId,
    project: impl Fn(&ObjectGraph, NodeId) -> Option<T>,
) -> Option<Vec<Option<T>>> {
    collection_nodes(graph, node)?
        .map(|item| match item {
            None => Some(None),
            Some(node) => project(graph, node).map(Some),
        })
        .collect()
}

enum CollectionNodes<'a> {
    References(std::slice::Iter<'a, Option<NodeId>>),
    Custom(std::slice::Iter<'a, CustomData>),
}

impl Iterator for CollectionNodes<'_> {
    type Item = Option<NodeId>;

    fn next(&mut self) -> Option<Self::Item> {
        match self {
            Self::References(items) => items.next().copied(),
            Self::Custom(items) => loop {
                match items.next()? {
                    CustomData::Value(node) => return Some(Some(*node)),
                    CustomData::Null => return Some(None),
                    CustomData::Block(_) => {}
                }
            },
        }
    }

    fn size_hint(&self) -> (usize, Option<usize>) {
        match self {
            Self::References(items) => (items.len(), Some(items.len())),
            Self::Custom(items) => (0, Some(items.len())),
        }
    }
}

fn collection_nodes(graph: &ObjectGraph, node: NodeId) -> Option<CollectionNodes<'_>> {
    match graph.node(node)? {
        ValueNode::Array {
            elements: ArrayElements::References(values),
            ..
        } => Some(CollectionNodes::References(values.iter())),
        ValueNode::Object { class_data } => {
            let data = class_data.iter().find(|data| {
                graph.class(data.class).is_some_and(|descriptor| {
                    matches!(
                        descriptor.name.as_str(),
                        "java.util.ArrayList"
                            | "java.util.LinkedList"
                            | "java.util.Vector"
                            | "java.util.HashSet"
                            | "java.util.LinkedHashSet"
                    )
                })
            })?;
            Some(CollectionNodes::Custom(data.custom_data.iter()))
        }
        _ => None,
    }
}

fn project_combat_group(graph: &ObjectGraph, node: NodeId) -> Option<CombatGroupView> {
    const CLASS: &str = "mage.view.CombatGroupView";
    if !is_class(graph, node, CLASS) {
        return None;
    }
    let attackers = reference_field(graph, node, CLASS, "attackers");
    let blockers = reference_field(graph, node, CLASS, "blockers");
    let defender_id = reference_field(graph, node, CLASS, "defenderId");
    Some(CombatGroupView {
        is_blocked: bool_field(graph, node, CLASS, "isBlocked"),
        attackers,
        attackers_cards: attackers.and_then(|cards| project_cards_view(graph, cards)),
        blockers,
        blockers_cards: blockers.and_then(|cards| project_cards_view(graph, cards)),
        defender_id,
        defender_id_uuid: defender_id.and_then(|id| uuid_string_node(graph, id)),
        defender_name: string_field(graph, node, CLASS, "defenderName"),
    })
}

fn project_revealed_view(graph: &ObjectGraph, node: NodeId) -> Option<RevealedView> {
    const CLASS: &str = "mage.view.RevealedView";
    if !is_class(graph, node, CLASS) {
        return None;
    }
    let cards = reference_field(graph, node, CLASS, "cards");
    Some(RevealedView {
        cards,
        cards_view: cards.and_then(|cards| project_cards_view(graph, cards)),
        name: string_field(graph, node, CLASS, "name"),
    })
}

fn project_exile_view(graph: &ObjectGraph, node: NodeId) -> Option<ExileView> {
    const CLASS: &str = "mage.view.ExileView";
    if !is_class(graph, node, CLASS) {
        return None;
    }
    let id = reference_field(graph, node, CLASS, "id");
    Some(ExileView {
        id,
        id_uuid: id.and_then(|id| uuid_string_node(graph, id)),
        name: string_field(graph, node, CLASS, "name"),
        cards_view: project_cards_view(graph, node),
    })
}

fn project_looked_at_view(graph: &ObjectGraph, node: NodeId) -> Option<LookedAtView> {
    const CLASS: &str = "mage.view.LookedAtView";
    if !is_class(graph, node, CLASS) {
        return None;
    }
    let cards = reference_field(graph, node, CLASS, "cards");
    Some(LookedAtView {
        cards,
        cards_typed: cards.and_then(|cards| project_simple_cards_view(graph, cards)),
        name: string_field(graph, node, CLASS, "name"),
    })
}

fn project_game_snapshot(graph: &ObjectGraph, node: NodeId) -> Option<GameSnapshotView> {
    const CLASS: &str = "mage.view.GameView";
    if !is_class(graph, node, CLASS) {
        return None;
    }

    let active_player_id = reference_field(graph, node, CLASS, "activePlayerId");
    let can_play_objects = reference_field(graph, node, CLASS, "canPlayObjects");
    let combat = reference_field(graph, node, CLASS, "combat");
    let companion = reference_field(graph, node, CLASS, "companion");
    let exiles = reference_field(graph, node, CLASS, "exiles");
    let looked_at = reference_field(graph, node, CLASS, "lookedAt");
    let my_hand = reference_field(graph, node, CLASS, "myHand");
    let my_helper_emblems = reference_field(graph, node, CLASS, "myHelperEmblems");
    let my_player_id = reference_field(graph, node, CLASS, "myPlayerId");
    let opponent_hands = reference_field(graph, node, CLASS, "opponentHands");
    let players = reference_field(graph, node, CLASS, "players");
    let revealed = reference_field(graph, node, CLASS, "revealed");
    let stack = reference_field(graph, node, CLASS, "stack");
    let watched_hands = reference_field(graph, node, CLASS, "watchedHands");

    Some(GameSnapshotView {
        buffer_time: int_field(graph, node, CLASS, "bufferTime"),
        game_cycle: int_field(graph, node, CLASS, "gameCycle"),
        priority_time: int_field(graph, node, CLASS, "priorityTime"),
        rollback_turns_allowed: bool_field(graph, node, CLASS, "rollbackTurnsAllowed"),
        special: bool_field(graph, node, CLASS, "special"),
        total_effects_count: int_field(graph, node, CLASS, "totalEffectsCount"),
        total_errors_count: int_field(graph, node, CLASS, "totalErrorsCount"),
        turn: int_field(graph, node, CLASS, "turn"),
        active_player_id,
        active_player_name: string_field(graph, node, CLASS, "activePlayerName"),
        can_play_objects,
        can_play_objects_typed: can_play_objects
            .and_then(|objects| project_playable_objects_list(graph, objects)),
        combat,
        combat_groups: combat
            .and_then(|items| project_collection(graph, items, project_combat_group)),
        companion,
        companion_views: companion
            .and_then(|items| project_collection(graph, items, project_revealed_view)),
        exiles,
        exile_views: exiles.and_then(|items| project_collection(graph, items, project_exile_view)),
        looked_at,
        looked_at_views: looked_at
            .and_then(|items| project_collection(graph, items, project_looked_at_view)),
        my_hand,
        my_hand_cards: my_hand.and_then(|cards| project_cards_view(graph, cards)),
        my_helper_emblems,
        my_helper_emblems_cards: my_helper_emblems
            .and_then(|cards| project_cards_view(graph, cards)),
        my_player_id,
        opponent_hands,
        opponent_hands_typed: opponent_hands
            .and_then(|hands| project_named_simple_cards_map(graph, hands)),
        phase: enum_field(graph, node, CLASS, "phase"),
        players,
        player_views: players
            .and_then(|items| project_collection(graph, items, project_player_view)),
        priority_player_name: string_field(graph, node, CLASS, "priorityPlayerName"),
        revealed,
        revealed_cards: revealed.and_then(|cards| project_cards_view(graph, cards)),
        revealed_views: revealed
            .and_then(|items| project_collection(graph, items, project_revealed_view)),
        stack,
        stack_cards: stack.and_then(|cards| project_cards_view(graph, cards)),
        step: enum_field(graph, node, CLASS, "step"),
        watched_hands,
        watched_hands_typed: watched_hands
            .and_then(|hands| project_named_simple_cards_map(graph, hands)),
    })
}

fn project_choice(graph: &ObjectGraph, node: NodeId) -> Option<ChoiceViewProjection> {
    const CLASS: &str = "mage.choices.ChoiceImpl";
    if !has_class_data(graph, node, CLASS) {
        return None;
    }
    let choices_node = reference_field(graph, node, CLASS, "choices");
    let key_choices_node = reference_field(graph, node, CLASS, "keyChoices");
    let sort_data_node = reference_field(graph, node, CLASS, "sortData");
    let hint_data_node = reference_field(graph, node, CLASS, "hintData");
    Some(ChoiceViewProjection {
        class_name: class_name(graph, node),
        message: string_field(graph, node, CLASS, "message"),
        sub_message: string_field(graph, node, CLASS, "subMessage"),
        required: bool_field(graph, node, CLASS, "required"),
        chosen_normal: bool_field(graph, node, CLASS, "chosenNormal"),
        chosen_special: bool_field(graph, node, CLASS, "chosenSpecial"),
        choices_node,
        choices: choices_node.and_then(|items| project_string_list(graph, items)),
        key_choices_node,
        key_choices: key_choices_node.and_then(|items| project_opaque_map_entries(graph, items)),
        search_enabled: bool_field(graph, node, CLASS, "searchEnabled"),
        search_text: string_field(graph, node, CLASS, "searchText"),
        hint_type: enum_field(graph, node, CLASS, "hintType"),
        special_enabled: bool_field(graph, node, CLASS, "specialEnabled"),
        special_can_be_empty: bool_field(graph, node, CLASS, "specialCanBeEmpty"),
        special_text: string_field(graph, node, CLASS, "specialText"),
        special_hint: string_field(graph, node, CLASS, "specialHint"),
        mana_color_choice: bool_field(graph, node, CLASS, "manaColorChoice"),
        selected_choice: string_field(graph, node, CLASS, "choice"),
        selected_choice_key: string_field(graph, node, CLASS, "choiceKey"),
        sort_data_node,
        sort_data: sort_data_node.and_then(|items| project_opaque_map_entries(graph, items)),
        hint_data_node,
        hint_data: hint_data_node.and_then(|items| project_opaque_map_entries(graph, items)),
    })
}

fn project_game_message(graph: &ObjectGraph, node: NodeId) -> Option<GameClientMessageView> {
    const CLASS: &str = "mage.view.GameClientMessage";
    if !is_class(graph, node, CLASS) {
        return None;
    }

    let cards_view1 = reference_field(graph, node, CLASS, "cardsView1");
    let cards_view2 = reference_field(graph, node, CLASS, "cardsView2");
    let choice = reference_field(graph, node, CLASS, "choice");
    let game_view = reference_field(graph, node, CLASS, "gameView");
    let messages = reference_field(graph, node, CLASS, "messages");
    let options = reference_field(graph, node, CLASS, "options");
    let targets = reference_field(graph, node, CLASS, "targets");

    Some(GameClientMessageView {
        flag: bool_field(graph, node, CLASS, "flag"),
        max: int_field(graph, node, CLASS, "max"),
        min: int_field(graph, node, CLASS, "min"),
        cards_view1,
        cards_view2,
        choice,
        choice_class_name: choice.and_then(|choice| class_name(graph, choice)),
        choice_typed: choice.and_then(|choice| project_choice(graph, choice)),
        game_view,
        game_view_typed: game_view.and_then(|view| project_game_snapshot(graph, view)),
        message: string_field(graph, node, CLASS, "message"),
        messages,
        multi_amount_messages: messages
            .and_then(|items| project_collection(graph, items, project_multi_amount_message)),
        options,
        options_entries: options.and_then(|items| project_opaque_map_entries(graph, items)),
        targets,
        target_value_class_names: targets
            .and_then(|items| collection_nodes(graph, items))
            .map(|nodes| {
                nodes
                    .map(|item| item.and_then(|id| class_name(graph, id)))
                    .collect()
            }),
        target_ids: targets.and_then(|items| project_uuid_collection(graph, items)),
        cards_view1_typed: cards_view1.and_then(|cards| project_cards_view(graph, cards)),
        cards_view2_typed: cards_view2.and_then(|cards| project_cards_view(graph, cards)),
    })
}

fn project_user_request(graph: &ObjectGraph, node: NodeId) -> Option<UserRequestMessageView> {
    const CLASS: &str = "mage.view.UserRequestMessage";
    if !is_class(graph, node, CLASS) {
        return None;
    }
    Some(UserRequestMessageView {
        window_size_ratio: double_field(graph, node, CLASS, "windowSizeRatio"),
        button1_action: enum_field(graph, node, CLASS, "button1Action"),
        button1_text: string_field(graph, node, CLASS, "button1Text"),
        button2_action: enum_field(graph, node, CLASS, "button2Action"),
        button2_text: string_field(graph, node, CLASS, "button2Text"),
        button3_action: enum_field(graph, node, CLASS, "button3Action"),
        button3_text: string_field(graph, node, CLASS, "button3Text"),
        game_id: reference_field(graph, node, CLASS, "gameId"),
        game_id_uuid: reference_field(graph, node, CLASS, "gameId")
            .and_then(|id| uuid_string_node(graph, id)),
        match_id: reference_field(graph, node, CLASS, "matchId"),
        match_id_uuid: reference_field(graph, node, CLASS, "matchId")
            .and_then(|id| uuid_string_node(graph, id)),
        message: string_field(graph, node, CLASS, "message"),
        related_user_id: reference_field(graph, node, CLASS, "relatedUserId"),
        related_user_id_uuid: reference_field(graph, node, CLASS, "relatedUserId")
            .and_then(|id| uuid_string_node(graph, id)),
        related_user_name: string_field(graph, node, CLASS, "relatedUserName"),
        room_id: reference_field(graph, node, CLASS, "roomId"),
        room_id_uuid: reference_field(graph, node, CLASS, "roomId")
            .and_then(|id| uuid_string_node(graph, id)),
        table_id: reference_field(graph, node, CLASS, "tableId"),
        table_id_uuid: reference_field(graph, node, CLASS, "tableId")
            .and_then(|id| uuid_string_node(graph, id)),
        title: string_field(graph, node, CLASS, "title"),
        tournament_id: reference_field(graph, node, CLASS, "tournamentId"),
        tournament_id_uuid: reference_field(graph, node, CLASS, "tournamentId")
            .and_then(|id| uuid_string_node(graph, id)),
    })
}

fn project_ability_picker(graph: &ObjectGraph, node: NodeId) -> Option<AbilityPickerView> {
    const CLASS: &str = "mage.view.AbilityPickerView";
    if !is_class(graph, node, CLASS) {
        return None;
    }
    let choices = reference_field(graph, node, CLASS, "choices");
    let game_view = reference_field(graph, node, CLASS, "gameView");
    Some(AbilityPickerView {
        choices,
        choices_typed: choices.and_then(|choices| project_uuid_string_map(graph, choices)),
        game_view,
        game_view_typed: game_view.and_then(|view| project_game_snapshot(graph, view)),
        message: string_field(graph, node, CLASS, "message"),
    })
}

fn project_game_end(graph: &ObjectGraph, node: NodeId) -> Option<GameEndView> {
    const CLASS: &str = "mage.view.GameEndView";
    if !is_class(graph, node, CLASS) {
        return None;
    }

    let client_player = reference_field(graph, node, CLASS, "clientPlayer");
    let match_view = reference_field(graph, node, CLASS, "matchView");
    let players = reference_field(graph, node, CLASS, "players");
    Some(GameEndView {
        loses: int_field(graph, node, CLASS, "loses"),
        wins: int_field(graph, node, CLASS, "wins"),
        wins_needed: int_field(graph, node, CLASS, "winsNeeded"),
        won: bool_field(graph, node, CLASS, "won"),
        additional_info: string_field(graph, node, CLASS, "additionalInfo"),
        client_player,
        client_player_typed: client_player.and_then(|player| project_player_view(graph, player)),
        end_time: reference_field(graph, node, CLASS, "endTime"),
        game_info: string_field(graph, node, CLASS, "gameInfo"),
        match_info: string_field(graph, node, CLASS, "matchInfo"),
        match_view,
        match_view_typed: match_view.and_then(|view| project_match_view(graph, view)),
        players,
        players_typed: players.and_then(|items| project_collection(graph, items, project_player_view)),
        start_time: reference_field(graph, node, CLASS, "startTime"),
    })
}

/// Project the pinned `roomGetFinishedMatches` result (`List<MatchView>`).
pub fn project_match_view_list(
    graph: &ObjectGraph,
    node: NodeId,
) -> Option<Vec<Option<MatchViewProjection>>> {
    project_collection(graph, node, project_match_view)
}

fn project_match_view(graph: &ObjectGraph, node: NodeId) -> Option<MatchViewProjection> {
    const CLASS: &str = "mage.view.MatchView";
    if !is_class(graph, node, CLASS) {
        return None;
    }
    let games = reference_field(graph, node, CLASS, "games");
    let match_id = reference_field(graph, node, CLASS, "matchId");
    let table_id = reference_field(graph, node, CLASS, "tableId");
    Some(MatchViewProjection {
        is_tournament: bool_field(graph, node, CLASS, "isTournament"),
        rated: bool_field(graph, node, CLASS, "rated"),
        replay_available: bool_field(graph, node, CLASS, "replayAvailable"),
        deck_type: string_field(graph, node, CLASS, "deckType"),
        end_time: reference_field(graph, node, CLASS, "endTime"),
        game_type: string_field(graph, node, CLASS, "gameType"),
        games,
        games_uuids: games.and_then(|items| project_uuid_collection(graph, items)),
        match_id,
        match_id_uuid: match_id.and_then(|id| uuid_string_node(graph, id)),
        match_name: string_field(graph, node, CLASS, "matchName"),
        players: string_field(graph, node, CLASS, "players"),
        result: string_field(graph, node, CLASS, "result"),
        start_time: reference_field(graph, node, CLASS, "startTime"),
        table_id,
        table_id_uuid: table_id.and_then(|id| uuid_string_node(graph, id)),
    })
}

fn project_opaque_map_entries(
    graph: &ObjectGraph,
    node: NodeId,
) -> Option<Vec<OpaqueMapEntryView>> {
    project_map_entries(graph, node, |key_node, value_node| OpaqueMapEntryView {
        key_text: key_node.and_then(|key| string_node(graph, key)),
        key_node,
        value_class_name: value_node.and_then(|value| class_name(graph, value)),
        value_string: value_node.and_then(|value| string_node(graph, value)),
        value_boolean: value_node.and_then(|value| bool_field(
            graph,
            value,
            "java.lang.Boolean",
            "value",
        )),
        value_integer: value_node.and_then(|value| int_field(
            graph,
            value,
            "java.lang.Integer",
            "value",
        )),
        value_strings: value_node.and_then(|value| project_string_list(graph, value)),
        value_uuids: value_node.and_then(|value| project_uuid_collection(graph, value)),
        value_node,
    })
}

fn project_string_list(graph: &ObjectGraph, node: NodeId) -> Option<Vec<Option<String>>> {
    collection_nodes(graph, node)?
        .map(|item| match item {
            None => Some(None),
            Some(node) => string_node(graph, node).map(Some),
        })
        .collect()
}

/// Project the stock `mage.view.TournamentView` payload returned by
/// tournament lookup RPCs and emitted by `TOURNAMENT_INIT` /
/// `TOURNAMENT_UPDATE`. Referenced objects remain in the original graph.
pub fn project_tournament_view(
    graph: &ObjectGraph,
    node: NodeId,
) -> Option<TournamentViewSummary> {
    const CLASS: &str = "mage.view.TournamentView";
    if !is_class(graph, node, CLASS) {
        return None;
    }

    let players_node = reference_field(graph, node, CLASS, "players");
    let rounds_node = reference_field(graph, node, CLASS, "rounds");
    Some(TournamentViewSummary {
        construction_time: int_field(graph, node, CLASS, "constructionTime"),
        watching_allowed: bool_field(graph, node, CLASS, "watchingAllowed"),
        end_time_node: reference_field(graph, node, CLASS, "endTime"),
        players_node,
        players: players_node.and_then(|items| {
            project_collection(graph, items, project_tournament_player)
        }),
        rounds_node,
        rounds: rounds_node.and_then(|items| {
            project_collection(graph, items, project_tournament_round)
        }),
        running_info: string_field(graph, node, CLASS, "runningInfo"),
        server_time_node: reference_field(graph, node, CLASS, "serverTime"),
        start_time_node: reference_field(graph, node, CLASS, "startTime"),
        step_start_time_node: reference_field(graph, node, CLASS, "stepStartTime"),
        tournament_name: string_field(graph, node, CLASS, "tournamentName"),
        tournament_state: string_field(graph, node, CLASS, "tournamentState"),
        tournament_type: string_field(graph, node, CLASS, "tournamentType"),
    })
}

fn project_tournament_player(
    graph: &ObjectGraph,
    node: NodeId,
) -> Option<TournamentPlayerSummary> {
    const CLASS: &str = "mage.view.TournamentPlayerView";
    if !is_class(graph, node, CLASS) {
        return None;
    }
    Some(TournamentPlayerSummary {
        points: int_field(graph, node, CLASS, "points"),
        quit: bool_field(graph, node, CLASS, "quit"),
        flag_name: string_field(graph, node, CLASS, "flagName"),
        history: string_field(graph, node, CLASS, "history"),
        name: string_field(graph, node, CLASS, "name"),
        results: string_field(graph, node, CLASS, "results"),
        state: string_field(graph, node, CLASS, "state"),
    })
}

fn project_tournament_round(
    graph: &ObjectGraph,
    node: NodeId,
) -> Option<TournamentRoundSummary> {
    const CLASS: &str = "mage.view.RoundView";
    if !is_class(graph, node, CLASS) {
        return None;
    }
    let games_node = reference_field(graph, node, CLASS, "games");
    Some(TournamentRoundSummary {
        games_node,
        games: games_node.and_then(|items| {
            project_collection(graph, items, project_tournament_game)
        }),
    })
}

fn project_tournament_game(
    graph: &ObjectGraph,
    node: NodeId,
) -> Option<TournamentGameSummary> {
    const CLASS: &str = "mage.view.TournamentGameView";
    if !is_class(graph, node, CLASS) {
        return None;
    }
    let game_id_node = reference_field(graph, node, CLASS, "gameId");
    let match_id_node = reference_field(graph, node, CLASS, "matchId");
    let table_id_node = reference_field(graph, node, CLASS, "tableId");
    Some(TournamentGameSummary {
        round_num: int_field(graph, node, CLASS, "roundNum"),
        game_id: game_id_node.and_then(|id| uuid_string_node(graph, id)),
        game_id_node,
        match_id: match_id_node.and_then(|id| uuid_string_node(graph, id)),
        match_id_node,
        players: string_field(graph, node, CLASS, "players"),
        result: string_field(graph, node, CLASS, "result"),
        state: string_field(graph, node, CLASS, "state"),
        table_id: table_id_node.and_then(|id| uuid_string_node(graph, id)),
        table_id_node,
    })
}

pub fn project_room_users_list(
    graph: &ObjectGraph,
    node: NodeId,
) -> Option<Vec<Option<RoomUsersSummary>>> {
    project_collection(graph, node, project_room_users_view)
}

fn project_room_users_view(graph: &ObjectGraph, node: NodeId) -> Option<RoomUsersSummary> {
    const CLASS: &str = "mage.view.RoomUsersView";
    if !is_class(graph, node, CLASS) {
        return None;
    }
    let users_view_node = reference_field(graph, node, CLASS, "usersView");
    Some(RoomUsersSummary {
        number_active_games: int_field(graph, node, CLASS, "numberActiveGames"),
        number_game_threads: int_field(graph, node, CLASS, "numberGameThreads"),
        number_max_games: int_field(graph, node, CLASS, "numberMaxGames"),
        users_view_node,
        users: users_view_node.and_then(|items| project_collection(graph, items, project_room_user)),
    })
}

fn project_room_user(graph: &ObjectGraph, node: NodeId) -> Option<RoomUserSummary> {
    const CLASS: &str = "mage.view.UsersView";
    if !is_class(graph, node, CLASS) {
        return None;
    }
    Some(RoomUserSummary {
        constructed_rating: int_field(graph, node, CLASS, "constructedRating"),
        general_rating: int_field(graph, node, CLASS, "generalRating"),
        limited_rating: int_field(graph, node, CLASS, "limitedRating"),
        match_quit_ratio: int_field(graph, node, CLASS, "matchQuitRatio"),
        tourney_quit_ratio: int_field(graph, node, CLASS, "tourneyQuitRatio"),
        flag_name: string_field(graph, node, CLASS, "flagName"),
        info_games: string_field(graph, node, CLASS, "infoGames"),
        info_ping: string_field(graph, node, CLASS, "infoPing"),
        match_history: string_field(graph, node, CLASS, "matchHistory"),
        tourney_history: string_field(graph, node, CLASS, "tourneyHistory"),
        user_name: string_field(graph, node, CLASS, "userName"),
    })
}

pub fn project_lobby_table_list(
    graph: &ObjectGraph,
    node: NodeId,
) -> Option<Vec<LobbyTableSummary>> {
    let items = collection_nodes(graph, node)?;
    let (_, capacity) = items.size_hint();
    let mut tables = Vec::with_capacity(capacity.unwrap_or(0));
    for table_node in items.flatten() {
        tables.push(project_lobby_table(graph, table_node)?);
    }
    Some(tables)
}

pub fn project_lobby_table(graph: &ObjectGraph, node: NodeId) -> Option<LobbyTableSummary> {
    const CLASS: &str = "mage.view.TableView";
    if !is_class(graph, node, CLASS) {
        return None;
    }
    let seats = reference_field(graph, node, CLASS, "seats")
        .and_then(|seats| project_lobby_seats(graph, seats))
        .unwrap_or_default();
    let table_id = reference_field(graph, node, CLASS, "tableId");
    let games = reference_field(graph, node, CLASS, "games");
    Some(LobbyTableSummary {
        table_id: table_id.and_then(|id| uuid_string_node(graph, id)),
        table_id_node: table_id,
        table_name: string_field(graph, node, CLASS, "tableName"),
        table_state: enum_field(graph, node, CLASS, "tableState"),
        table_state_text: string_field(graph, node, CLASS, "tableStateText"),
        game_type: string_field(graph, node, CLASS, "gameType"),
        deck_type: string_field(graph, node, CLASS, "deckType"),
        controller_name: string_field(graph, node, CLASS, "controllerName"),
        additional_info_full: string_field(graph, node, CLASS, "additionalInfoFull"),
        additional_info_short: string_field(graph, node, CLASS, "additionalInfoShort"),
        create_time: reference_field(graph, node, CLASS, "createTime"),
        games,
        games_uuids: games.and_then(|items| project_uuid_collection(graph, items)),
        minimum_rating: string_field(graph, node, CLASS, "minimumRating"),
        quit_ratio: string_field(graph, node, CLASS, "quitRatio"),
        seats_info: string_field(graph, node, CLASS, "seatsInfo"),
        skill_level: enum_field(graph, node, CLASS, "skillLevel"),
        is_tournament: bool_field(graph, node, CLASS, "isTournament"),
        limited: bool_field(graph, node, CLASS, "limited"),
        passworded: bool_field(graph, node, CLASS, "passworded"),
        rated: bool_field(graph, node, CLASS, "rated"),
        spectators_allowed: bool_field(graph, node, CLASS, "spectatorsAllowed"),
        seats,
    })
}

fn project_lobby_seats(
    graph: &ObjectGraph,
    node: NodeId,
) -> Option<Vec<Option<LobbySeatSummary>>> {
    collection_nodes(graph, node)?
        .map(|item| match item {
            None => Some(None),
            Some(seat_node) => {
                const CLASS: &str = "mage.view.SeatView";
                if !is_class(graph, seat_node, CLASS) {
                    return Some(None);
                }
                let player_id = reference_field(graph, seat_node, CLASS, "playerId");
                Some(Some(LobbySeatSummary {
                    player_id: player_id.and_then(|id| uuid_string_node(graph, id)),
                    player_id_node: player_id,
                    player_name: string_field(graph, seat_node, CLASS, "playerName"),
                    player_type: enum_field(graph, seat_node, CLASS, "playerType"),
                    flag_name: string_field(graph, seat_node, CLASS, "flagName"),
                    history: string_field(graph, seat_node, CLASS, "history"),
                    general_rating: int_field(graph, seat_node, CLASS, "generalRating"),
                    limited_rating: int_field(graph, seat_node, CLASS, "limitedRating"),
                    constructed_rating: int_field(graph, seat_node, CLASS, "constructedRating"),
                }))
            }
        })
        .collect()
}

fn opaque(graph: &ObjectGraph, node: NodeId) -> TypedCallbackPayload {
    TypedCallbackPayload::Opaque {
        class_name: class_name(graph, node),
        node,
    }
}

fn is_class(graph: &ObjectGraph, node: NodeId, expected: &str) -> bool {
    match graph.node(node) {
        Some(ValueNode::String(_)) => expected == "java.lang.String",
        Some(ValueNode::Enum { class, .. })
        | Some(ValueNode::Array { class, .. })
        | Some(ValueNode::Class(class)) => graph
            .class(*class)
            .is_some_and(|descriptor| descriptor.name == expected),
        Some(ValueNode::Object { class_data }) => class_data
            .iter()
            .rev()
            .find_map(|data| graph.class(data.class))
            .is_some_and(|descriptor| descriptor.name == expected),
        None => false,
    }
}

fn class_name(graph: &ObjectGraph, node: NodeId) -> Option<String> {
    match graph.node(node)? {
        ValueNode::String(_) => Some("java.lang.String".to_owned()),
        ValueNode::Enum { class, .. } => graph.class(*class).map(|class| class.name.clone()),
        ValueNode::Array { class, .. } => graph.class(*class).map(|class| class.name.clone()),
        ValueNode::Object { class_data } => class_data
            .iter()
            .rev()
            .find_map(|data| graph.class(data.class).map(|class| class.name.clone())),
        ValueNode::Class(class) => graph.class(*class).map(|class| class.name.clone()),
    }
}

fn field_value<'a>(
    graph: &'a ObjectGraph,
    node: NodeId,
    expected_class: &str,
    field_name: &str,
) -> Option<&'a FieldValue> {
    let ValueNode::Object { class_data } = graph.node(node)? else {
        return None;
    };
    for data in class_data.iter().rev() {
        let descriptor = graph.class(data.class)?;
        if descriptor.name != expected_class {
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
    expected_class: &str,
    field_name: &str,
) -> Option<NodeId> {
    match field_value(graph, node, expected_class, field_name)? {
        FieldValue::Reference(value) => *value,
        FieldValue::Primitive(_) => None,
    }
}

fn string_node(graph: &ObjectGraph, node: NodeId) -> Option<String> {
    match graph.node(node)? {
        ValueNode::String(value) => value.try_to_string(),
        _ => None,
    }
}

fn string_field(
    graph: &ObjectGraph,
    node: NodeId,
    expected_class: &str,
    field_name: &str,
) -> Option<String> {
    let node = reference_field(graph, node, expected_class, field_name)?;
    string_node(graph, node)
}

fn enum_field(
    graph: &ObjectGraph,
    node: NodeId,
    expected_class: &str,
    field_name: &str,
) -> Option<String> {
    let node = reference_field(graph, node, expected_class, field_name)?;
    match graph.node(node)? {
        ValueNode::Enum { constant, .. } => constant.try_to_string(),
        ValueNode::String(value) => value.try_to_string(),
        _ => None,
    }
}

fn int_field(
    graph: &ObjectGraph,
    node: NodeId,
    expected_class: &str,
    field_name: &str,
) -> Option<i32> {
    match field_value(graph, node, expected_class, field_name)? {
        FieldValue::Primitive(PrimitiveValue::Int(value)) => Some(*value),
        _ => None,
    }
}

fn bool_field(
    graph: &ObjectGraph,
    node: NodeId,
    expected_class: &str,
    field_name: &str,
) -> Option<bool> {
    match field_value(graph, node, expected_class, field_name)? {
        FieldValue::Primitive(PrimitiveValue::Boolean(value)) => Some(*value),
        _ => None,
    }
}

fn long_field(
    graph: &ObjectGraph,
    node: NodeId,
    expected_class: &str,
    field_name: &str,
) -> Option<i64> {
    match field_value(graph, node, expected_class, field_name)? {
        FieldValue::Primitive(PrimitiveValue::Long(value)) => Some(*value),
        _ => None,
    }
}

fn uuid_string_node(graph: &ObjectGraph, node: NodeId) -> Option<String> {
    const UUID_CLASS: &str = "java.util.UUID";
    if class_name(graph, node).as_deref() != Some(UUID_CLASS) {
        return None;
    }
    let most_significant = long_field(graph, node, UUID_CLASS, "mostSigBits")?;
    let least_significant = long_field(graph, node, UUID_CLASS, "leastSigBits")?;
    let hex = format!("{most_significant:016x}{least_significant:016x}");
    Some(format!(
        "{}-{}-{}-{}-{}",
        &hex[0..8],
        &hex[8..12],
        &hex[12..16],
        &hex[16..20],
        &hex[20..32],
    ))
}

fn double_field(
    graph: &ObjectGraph,
    node: NodeId,
    expected_class: &str,
    field_name: &str,
) -> Option<f64> {
    match field_value(graph, node, expected_class, field_name)? {
        FieldValue::Primitive(PrimitiveValue::Double(value)) => Some(*value),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use xmage_java_ser::{ClassData, ClassDescriptor, ClassField, GraphBuilder};

    fn descriptor(name: &str, fields: &[ClassField]) -> ClassDescriptor {
        ClassDescriptor {
            name: name.into(),
            serial_version_uid: 1,
            flags: 0x02,
            fields: fields.to_vec(),
            proxy_interfaces: vec![],
            annotations: vec![],
            superclass: None,
        }
    }

    fn add_string(builder: &mut GraphBuilder, value: &str) -> NodeId {
        let node = builder.reserve_node().unwrap();
        builder
            .define_node(node, ValueNode::String(value.into()))
            .unwrap();
        node
    }

    fn add_reference_array(
        builder: &mut GraphBuilder,
        class: xmage_java_ser::ClassId,
        values: Vec<Option<NodeId>>,
    ) -> NodeId {
        let node = builder.reserve_node().unwrap();
        builder
            .define_node(
                node,
                ValueNode::Array {
                    class,
                    elements: ArrayElements::References(values),
                },
            )
            .unwrap();
        node
    }

    fn add_uuid(
        builder: &mut GraphBuilder,
        class: xmage_java_ser::ClassId,
        most_significant_bits: i64,
        least_significant_bits: i64,
    ) -> NodeId {
        let node = builder.reserve_node().unwrap();
        builder
            .define_node(
                node,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Long(most_significant_bits)),
                            FieldValue::Primitive(PrimitiveValue::Long(least_significant_bits)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();
        node
    }
    fn add_string_to_graph_for_test(value: &str) -> (ObjectGraph, NodeId) {
        let mut builder = GraphBuilder::new();
        let node = add_string(&mut builder, value);
        (builder.finish().unwrap(), node)
    }

    fn callback(graph: ObjectGraph, node: NodeId, method: &str) -> DecodedClientCallback {
        DecodedClientCallback {
            envelope: CallbackEnvelope::new(
                method,
                1,
                None,
                bytes::Bytes::from_static(b"callback-wire"),
                None,
            ),
            payload_graph: graph,
            payload_node: Some(node),
            payload_was_compressed: false,
            decompressed_payload_bytes: 0,
        }
    }

    #[test]
    fn enum_projection_preserves_java_constant_names() {
        let mut builder = GraphBuilder::new();
        let class = builder
            .add_class(ClassDescriptor {
                name: "mage.constants.CardType".into(),
                serial_version_uid: 1,
                flags: 0x12,
                fields: vec![],
                proxy_interfaces: vec![],
                annotations: vec![],
                superclass: None,
            })
            .unwrap();
        let value = builder.reserve_node().unwrap();
        builder
            .define_node(
                value,
                ValueNode::Enum {
                    class,
                    constant: "CREATURE".into(),
                },
            )
            .unwrap();

        let graph = builder.finish().unwrap();
        assert_eq!(enum_node(&graph, value).as_deref(), Some("CREATURE"));
    }

    #[test]
    fn classifies_every_server_callback_and_preserves_the_update_inform_distinction() {
        assert_eq!(CallbackMethod::ALL.len(), 43);
        assert!(
            CallbackMethod::ALL
                .iter()
                .all(|method| { classify_callback(Some(*method)) != ClientEventKind::Unknown })
        );
        assert_eq!(
            classify_callback(Some(CallbackMethod::GameUpdate)),
            ClientEventKind::Update(UpdateEventKind::GameSnapshot)
        );
        assert_eq!(
            classify_callback(Some(CallbackMethod::GameUpdateAndInform)),
            ClientEventKind::Update(UpdateEventKind::GameSnapshotWithInform)
        );
        assert_eq!(classify_callback(None), ClientEventKind::Unknown);
    }

    #[test]
    fn projects_chat_message_fields_while_preserving_the_graph() {
        let mut builder = GraphBuilder::new();
        let class = builder
            .add_class(descriptor(
                "mage.view.ChatMessage",
                &[
                    ClassField {
                        name: "username".into(),
                        type_code: b'L',
                        signature: Some("Ljava/lang/String;".into()),
                    },
                    ClassField {
                        name: "message".into(),
                        type_code: b'L',
                        signature: Some("Ljava/lang/String;".into()),
                    },
                    ClassField {
                        name: "turnInfo".into(),
                        type_code: b'L',
                        signature: Some("Ljava/lang/String;".into()),
                    },
                    ClassField {
                        name: "messageType".into(),
                        type_code: b'L',
                        signature: Some("Ljava/lang/Object;".into()),
                    },
                    ClassField {
                        name: "color".into(),
                        type_code: b'L',
                        signature: Some("Ljava/lang/Object;".into()),
                    },
                    ClassField {
                        name: "soundToPlay".into(),
                        type_code: b'L',
                        signature: Some("Ljava/lang/Object;".into()),
                    },
                    ClassField {
                        name: "time".into(),
                        type_code: b'L',
                        signature: Some("Ljava/util/Date;".into()),
                    },
                ],
            ))
            .unwrap();
        let username = add_string(&mut builder, "Alice");
        let message = add_string(&mut builder, "Good game");
        let turn_info = add_string(&mut builder, "Turn 3");
        let node = builder.reserve_node().unwrap();
        builder
            .define_node(
                node,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class,
                        fields: vec![
                            FieldValue::Reference(Some(username)),
                            FieldValue::Reference(Some(message)),
                            FieldValue::Reference(Some(turn_info)),
                            FieldValue::Reference(None),
                            FieldValue::Reference(None),
                            FieldValue::Reference(None),
                            FieldValue::Reference(None),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let decoded = callback(builder.finish().unwrap(), node, "CHATMESSAGE");
        let event = ClientEvent::from_callback(decoded);
        assert_eq!(
            event.kind(),
            ClientEventKind::Message(MessageEventKind::Chat)
        );
        let TypedCallbackPayload::ChatMessage(view) = event.payload() else {
            panic!("expected typed chat message");
        };
        assert_eq!(view.username.as_deref(), Some("Alice"));
        assert_eq!(view.message.as_deref(), Some("Good game"));
        assert_eq!(view.turn_info.as_deref(), Some("Turn 3"));
        assert!(event.callback().payload_graph.node(node).is_some());
    }

    #[test]
    fn projects_user_request_dialog_without_guessing_missing_actions() {
        let mut builder = GraphBuilder::new();
        let uuid_class = builder
            .add_class(descriptor(
                "java.util.UUID",
                &[
                    ClassField { name: "mostSigBits".into(), type_code: b'J', signature: None },
                    ClassField { name: "leastSigBits".into(), type_code: b'J', signature: None },
                ],
            ))
            .unwrap();
        let class = builder
            .add_class(descriptor(
                "mage.view.UserRequestMessage",
                &[
                    ClassField {
                        name: "windowSizeRatio".into(),
                        type_code: b'D',
                        signature: None,
                    },
                    ClassField {
                        name: "title".into(),
                        type_code: b'L',
                        signature: Some("Ljava/lang/String;".into()),
                    },
                    ClassField {
                        name: "message".into(),
                        type_code: b'L',
                        signature: Some("Ljava/lang/String;".into()),
                    },
                    ClassField {
                        name: "button1Text".into(),
                        type_code: b'L',
                        signature: Some("Ljava/lang/String;".into()),
                    },
                    ClassField {
                        name: "button1Action".into(),
                        type_code: b'L',
                        signature: Some("Lmage/constants/PlayerAction;".into()),
                    },
                    ClassField { name: "gameId".into(), type_code: b'L', signature: Some("Ljava/util/UUID;".into()) },
                    ClassField { name: "matchId".into(), type_code: b'L', signature: Some("Ljava/util/UUID;".into()) },
                    ClassField { name: "relatedUserId".into(), type_code: b'L', signature: Some("Ljava/util/UUID;".into()) },
                    ClassField { name: "roomId".into(), type_code: b'L', signature: Some("Ljava/util/UUID;".into()) },
                    ClassField { name: "tableId".into(), type_code: b'L', signature: Some("Ljava/util/UUID;".into()) },
                    ClassField { name: "tournamentId".into(), type_code: b'L', signature: Some("Ljava/util/UUID;".into()) },
                ],
            ))
            .unwrap();
        let title = add_string(&mut builder, "Reconnect?");
        let message = add_string(&mut builder, "The game session was interrupted.");
        let button_text = add_string(&mut builder, "Reconnect");
        let button_action = add_string(&mut builder, "RECONNECT");
        let request_id = add_uuid(&mut builder, uuid_class, 0x1234_5678_90ab_cdef, 0x1234_5678_90ab_cdef);
        let node = builder.reserve_node().unwrap();
        builder
            .define_node(
                node,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Double(0.75)),
                            FieldValue::Reference(Some(title)),
                            FieldValue::Reference(Some(message)),
                            FieldValue::Reference(Some(button_text)),
                            FieldValue::Reference(Some(button_action)),
                            FieldValue::Reference(Some(request_id)),
                            FieldValue::Reference(Some(request_id)),
                            FieldValue::Reference(Some(request_id)),
                            FieldValue::Reference(Some(request_id)),
                            FieldValue::Reference(Some(request_id)),
                            FieldValue::Reference(Some(request_id)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let event = ClientEvent::from_callback(callback(
            builder.finish().unwrap(),
            node,
            "USER_REQUEST_DIALOG",
        ));
        assert_eq!(
            event.kind(),
            ClientEventKind::Prompt(PromptEventKind::UserRequest)
        );
        let TypedCallbackPayload::UserRequest(view) = event.payload() else {
            panic!("expected typed user-request view");
        };
        assert_eq!(view.title.as_deref(), Some("Reconnect?"));
        assert_eq!(
            view.message.as_deref(),
            Some("The game session was interrupted.")
        );
        assert_eq!(view.button1_text.as_deref(), Some("Reconnect"));
        assert_eq!(view.button1_action.as_deref(), Some("RECONNECT"));
        assert_eq!(view.button2_text, None);
        assert_eq!(view.button3_action, None);
        assert_eq!(view.window_size_ratio, Some(0.75));
        assert_eq!(view.game_id_uuid.as_deref(), Some("12345678-90ab-cdef-1234-567890abcdef"));
        assert_eq!(view.match_id_uuid, view.game_id_uuid);
        assert_eq!(view.related_user_id_uuid, view.game_id_uuid);
        assert_eq!(view.room_id_uuid, view.game_id_uuid);
        assert_eq!(view.table_id_uuid, view.game_id_uuid);
        assert_eq!(view.tournament_id_uuid, view.game_id_uuid);
    }

    #[test]
    fn projects_game_prompt_range_and_message_as_optional_typed_fields() {
        let mut builder = GraphBuilder::new();
        let class = builder
            .add_class(descriptor(
                "mage.view.GameClientMessage",
                &[
                    ClassField {
                        name: "flag".into(),
                        type_code: b'Z',
                        signature: None,
                    },
                    ClassField {
                        name: "max".into(),
                        type_code: b'I',
                        signature: None,
                    },
                    ClassField {
                        name: "min".into(),
                        type_code: b'I',
                        signature: None,
                    },
                    ClassField {
                        name: "message".into(),
                        type_code: b'L',
                        signature: Some("Ljava/lang/String;".into()),
                    },
                ],
            ))
            .unwrap();
        let message = add_string(&mut builder, "Choose an amount");
        let node = builder.reserve_node().unwrap();
        builder
            .define_node(
                node,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Boolean(true)),
                            FieldValue::Primitive(PrimitiveValue::Int(9)),
                            FieldValue::Primitive(PrimitiveValue::Int(2)),
                            FieldValue::Reference(Some(message)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let event = ClientEvent::from_callback(callback(
            builder.finish().unwrap(),
            node,
            "GAME_GET_AMOUNT",
        ));
        assert_eq!(
            event.kind(),
            ClientEventKind::Prompt(PromptEventKind::GetAmount)
        );
        let TypedCallbackPayload::GameMessage(view) = event.payload() else {
            panic!("expected typed game-prompt view");
        };
        assert_eq!(view.min, Some(2));
        assert_eq!(view.max, Some(9));
        assert_eq!(view.flag, Some(true));
        assert_eq!(view.message.as_deref(), Some("Choose an amount"));
        assert_eq!(view.targets, None);
    }

    #[test]
    fn projects_player_command_list_with_polymorphic_command_objects() {
        let mut builder = GraphBuilder::new();
        let uuid_class = builder
            .add_class(descriptor(
                "java.util.UUID",
                &[
                    ClassField { name: "mostSigBits".into(), type_code: b'J', signature: None },
                    ClassField { name: "leastSigBits".into(), type_code: b'J', signature: None },
                ],
            ))
            .unwrap();

        let mut list_descriptor = descriptor("java.util.ArrayList", &[]);
        list_descriptor.flags = 0x03;
        let list_class = builder.add_class(list_descriptor).unwrap();

        let make_object = |builder: &mut GraphBuilder, class_name: &str, n: i64| {
            let id = add_uuid(builder, uuid_class, n, n);
            let name = add_string(builder, class_name);
            let class = builder
                .add_class(descriptor(
                    class_name,
                    &[
                        ClassField { name: "id".into(), type_code: b'L', signature: Some("Ljava/util/UUID;".into()) },
                        ClassField { name: "name".into(), type_code: b'L', signature: Some("Ljava/lang/String;".into()) },
                    ],
                ))
                .unwrap();
            let node = builder.reserve_node().unwrap();
            builder
                .define_node(
                    node,
                    ValueNode::Object {
                        class_data: vec![ClassData {
                            class,
                            fields: vec![
                                FieldValue::Reference(Some(id)),
                                FieldValue::Reference(Some(name)),
                            ],
                            custom_data: vec![],
                        }],
                    },
                )
                .unwrap();
            node
        };

        let emblem = make_object(&mut builder, "mage.view.EmblemView", 1);
        let plane = make_object(&mut builder, "mage.view.PlaneView", 2);
        let dungeon = make_object(&mut builder, "mage.view.DungeonView", 3);

        let commander_id = add_uuid(&mut builder, uuid_class, 4, 4);
        let commander_name = add_string(&mut builder, "Commander");
        let simple_card = builder
            .add_class(descriptor(
                "mage.view.SimpleCardView",
                &[ClassField { name: "id".into(), type_code: b'L', signature: Some("Ljava/util/UUID;".into()) }],
            ))
            .unwrap();
        let mut card_descriptor = descriptor(
            "mage.view.CardView",
            &[ClassField { name: "name".into(), type_code: b'L', signature: Some("Ljava/lang/String;".into()) }],
        );
        card_descriptor.superclass = Some(simple_card);
        let card = builder.add_class(card_descriptor).unwrap();

        let mut commander_descriptor = descriptor("mage.view.CommanderView", &[]);
        commander_descriptor.superclass = Some(card);
        let commander_class = builder.add_class(commander_descriptor).unwrap();
        let commander = builder.reserve_node().unwrap();
        builder
            .define_node(
                commander,
                ValueNode::Object {
                    class_data: vec![
                        ClassData {
                            class: simple_card,
                            fields: vec![FieldValue::Reference(Some(commander_id))],
                            custom_data: vec![],
                        },
                        ClassData {
                            class: card,
                            fields: vec![FieldValue::Reference(Some(commander_name))],
                            custom_data: vec![],
                        },
                        ClassData { class: commander_class, fields: vec![], custom_data: vec![] },
                    ],
                },
            )
            .unwrap();

        let unknown_class = builder
            .add_class(descriptor("mage.view.FutureCommandObjectView", &[]))
            .unwrap();
        let unknown = builder.reserve_node().unwrap();
        builder
            .define_node(
                unknown,
                ValueNode::Object {
                    class_data: vec![ClassData { class: unknown_class, fields: vec![], custom_data: vec![] }],
                },
            )
            .unwrap();

        let command_list = builder.reserve_node().unwrap();
        builder
            .define_node(
                command_list,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: list_class,
                        fields: vec![],
                        custom_data: vec![
                            CustomData::Block(vec![0, 0, 0, 5]),
                            CustomData::Value(emblem),
                            CustomData::Value(plane),
                            CustomData::Value(dungeon),
                            CustomData::Value(commander),
                            CustomData::Value(unknown),
                        ],
                    }],
                },
            )
            .unwrap();

        let player_class = builder
            .add_class(descriptor(
                "mage.view.PlayerView",
                &[ClassField { name: "commandList".into(), type_code: b'L', signature: Some("Ljava/util/List;".into()) }],
            ))
            .unwrap();
        let player = builder.reserve_node().unwrap();
        builder
            .define_node(
                player,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: player_class,
                        fields: vec![FieldValue::Reference(Some(command_list))],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let graph = builder.finish().unwrap();
        let objects = project_player_view(&graph, player)
            .unwrap()
            .command_list_objects
            .unwrap();
        assert_eq!(objects.len(), 5);

        for (index, expected) in [
            "mage.view.EmblemView",
            "mage.view.PlaneView",
            "mage.view.DungeonView",
            "mage.view.CommanderView",
        ]
        .into_iter()
        .enumerate()
        {
            assert_eq!(objects[index].as_ref().unwrap().class_name.as_deref(), Some(expected));
            assert_eq!(objects[index].as_ref().unwrap().id_uuid.as_deref(), Some(
                format!("00000000-0000-000{n}-0000-00000000000{n}", n = index + 1).as_str()
            ));
        }
        assert_eq!(objects[0].as_ref().unwrap().name.as_deref(), Some("mage.view.EmblemView"));
        assert_eq!(objects[1].as_ref().unwrap().name.as_deref(), Some("mage.view.PlaneView"));
        assert_eq!(objects[2].as_ref().unwrap().name.as_deref(), Some("mage.view.DungeonView"));
        assert_eq!(objects[3].as_ref().unwrap().name.as_deref(), Some("Commander"));
        assert!(objects[3].as_ref().unwrap().card_view.is_some());

        let unknown_view = objects[4].as_ref().unwrap();
        assert_eq!(unknown_view.node, unknown);
        assert_eq!(unknown_view.class_name.as_deref(), Some("mage.view.FutureCommandObjectView"));
        assert!(unknown_view.name.is_none());
    }

    #[test]
    fn projects_player_view_summaries_from_game_snapshot_list() {
        let mut builder = GraphBuilder::new();
        let player_class = builder
            .add_class(descriptor(
                "mage.view.PlayerView",
                &[
                    ClassField {
                        name: "name".into(),
                        type_code: b'L',
                        signature: Some("Ljava/lang/String;".into()),
                    },
                    ClassField {
                        name: "life".into(),
                        type_code: b'I',
                        signature: None,
                    },
                    ClassField {
                        name: "isActive".into(),
                        type_code: b'Z',
                        signature: None,
                    },
                    ClassField {
                        name: "priorityTimeSavedTimeMs".into(),
                        type_code: b'J',
                        signature: None,
                    },
                ],
            ))
            .unwrap();
        let player_name = add_string(&mut builder, "Alice");
        let player_node = builder.reserve_node().unwrap();
        builder
            .define_node(
                player_node,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: player_class,
                        fields: vec![
                            FieldValue::Reference(Some(player_name)),
                            FieldValue::Primitive(PrimitiveValue::Int(24)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(true)),
                            FieldValue::Primitive(PrimitiveValue::Long(12_500)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let mut list_descriptor = descriptor("java.util.ArrayList", &[]);
        list_descriptor.flags = 0x03;
        let list_class = builder.add_class(list_descriptor).unwrap();
        let list_node = builder.reserve_node().unwrap();
        builder
            .define_node(
                list_node,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: list_class,
                        fields: vec![],
                        custom_data: vec![
                            CustomData::Block(vec![0, 0, 0, 1]),
                            CustomData::Value(player_node),
                        ],
                    }],
                },
            )
            .unwrap();

        let game_class = builder
            .add_class(descriptor(
                "mage.view.GameView",
                &[ClassField {
                    name: "players".into(),
                    type_code: b'L',
                    signature: Some("Ljava/util/List;".into()),
                }],
            ))
            .unwrap();
        let game_node = builder.reserve_node().unwrap();
        builder
            .define_node(
                game_node,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: game_class,
                        fields: vec![FieldValue::Reference(Some(list_node))],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let event = ClientEvent::from_callback(callback(
            builder.finish().unwrap(),
            game_node,
            "GAME_UPDATE",
        ));
        let TypedCallbackPayload::GameSnapshot(snapshot) = event.payload() else {
            panic!("expected typed game snapshot");
        };
        let players = snapshot.player_views.as_ref().unwrap();
        assert_eq!(players.len(), 1);
        let player = players[0].as_ref().unwrap();
        assert_eq!(player.name.as_deref(), Some("Alice"));
        assert_eq!(player.life, Some(24));
        assert_eq!(player.is_active, Some(true));
        assert_eq!(player.priority_time_saved_time_ms, Some(12_500));
        assert_eq!(snapshot.players, Some(list_node));
    }

    #[test]
    fn projects_draft_view_and_pick_details_from_draft_message() {
        let mut builder = GraphBuilder::new();
        let draft_view_class = builder
            .add_class(descriptor(
                "mage.view.DraftView",
                &[
                    ClassField {
                        name: "boosterNum".into(),
                        type_code: b'I',
                        signature: None,
                    },
                    ClassField {
                        name: "cardNum".into(),
                        type_code: b'I',
                        signature: None,
                    },
                    ClassField {
                        name: "isCube".into(),
                        type_code: b'Z',
                        signature: None,
                    },
                ],
            ))
            .unwrap();
        let draft_view_node = builder.reserve_node().unwrap();
        builder
            .define_node(
                draft_view_node,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: draft_view_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Int(2)),
                            FieldValue::Primitive(PrimitiveValue::Int(5)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(false)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let draft_pick_class = builder
            .add_class(descriptor(
                "mage.view.DraftPickView",
                &[
                    ClassField {
                        name: "picking".into(),
                        type_code: b'Z',
                        signature: None,
                    },
                    ClassField {
                        name: "timeout".into(),
                        type_code: b'I',
                        signature: None,
                    },
                ],
            ))
            .unwrap();
        let draft_pick_node = builder.reserve_node().unwrap();
        builder
            .define_node(
                draft_pick_node,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: draft_pick_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Boolean(true)),
                            FieldValue::Primitive(PrimitiveValue::Int(30)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let message_class = builder
            .add_class(descriptor(
                "mage.view.DraftClientMessage",
                &[
                    ClassField {
                        name: "draftPickView".into(),
                        type_code: b'L',
                        signature: Some("Lmage/view/DraftPickView;".into()),
                    },
                    ClassField {
                        name: "draftView".into(),
                        type_code: b'L',
                        signature: Some("Lmage/view/DraftView;".into()),
                    },
                ],
            ))
            .unwrap();
        let message_node = builder.reserve_node().unwrap();
        builder
            .define_node(
                message_node,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: message_class,
                        fields: vec![
                            FieldValue::Reference(Some(draft_pick_node)),
                            FieldValue::Reference(Some(draft_view_node)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let event = ClientEvent::from_callback(callback(
            builder.finish().unwrap(),
            message_node,
            "DRAFT_PICK",
        ));
        let TypedCallbackPayload::DraftMessage(view) = event.payload() else {
            panic!("expected typed draft message");
        };
        let draft = view.draft_view_typed.as_ref().unwrap();
        assert_eq!(draft.booster_num, Some(2));
        assert_eq!(draft.card_num, Some(5));
        assert_eq!(draft.is_cube, Some(false));
        let pick = view.draft_pick_view_typed.as_ref().unwrap();
        assert_eq!(pick.picking, Some(true));
        assert_eq!(pick.timeout, Some(30));
        assert_eq!(view.draft_view, Some(draft_view_node));
        assert_eq!(view.draft_pick_view, Some(draft_pick_node));
    }

    #[test]
    fn projects_multi_amount_messages_from_game_prompt_list() {
        let mut builder = GraphBuilder::new();
        let label = add_string(&mut builder, "Choose payment amount");
        let amount_class = builder
            .add_class(descriptor(
                "mage.util.MultiAmountMessage",
                &[
                    ClassField {
                        name: "defaultValue".into(),
                        type_code: b'I',
                        signature: None,
                    },
                    ClassField {
                        name: "max".into(),
                        type_code: b'I',
                        signature: None,
                    },
                    ClassField {
                        name: "min".into(),
                        type_code: b'I',
                        signature: None,
                    },
                    ClassField {
                        name: "message".into(),
                        type_code: b'L',
                        signature: Some("Ljava/lang/String;".into()),
                    },
                ],
            ))
            .unwrap();
        let amount_node = builder.reserve_node().unwrap();
        builder
            .define_node(
                amount_node,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: amount_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Int(3)),
                            FieldValue::Primitive(PrimitiveValue::Int(7)),
                            FieldValue::Primitive(PrimitiveValue::Int(1)),
                            FieldValue::Reference(Some(label)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let mut list_descriptor = descriptor("java.util.ArrayList", &[]);
        list_descriptor.flags = 0x03;
        let list_class = builder.add_class(list_descriptor).unwrap();
        let list_node = builder.reserve_node().unwrap();
        builder
            .define_node(
                list_node,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: list_class,
                        fields: vec![],
                        custom_data: vec![
                            CustomData::Block(vec![0, 0, 0, 1]),
                            CustomData::Value(amount_node),
                        ],
                    }],
                },
            )
            .unwrap();

        let message_class = builder
            .add_class(descriptor(
                "mage.view.GameClientMessage",
                &[ClassField {
                    name: "messages".into(),
                    type_code: b'L',
                    signature: Some("Ljava/util/List;".into()),
                }],
            ))
            .unwrap();
        let message_node = builder.reserve_node().unwrap();
        builder
            .define_node(
                message_node,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: message_class,
                        fields: vec![FieldValue::Reference(Some(list_node))],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let event = ClientEvent::from_callback(callback(
            builder.finish().unwrap(),
            message_node,
            "GAME_GET_MULTI_AMOUNT",
        ));
        let TypedCallbackPayload::GameMessage(view) = event.payload() else {
            panic!("expected typed game prompt");
        };
        let messages = view.multi_amount_messages.as_ref().unwrap();
        assert_eq!(messages.len(), 1);
        let amount = messages[0].as_ref().unwrap();
        assert_eq!(amount.default_value, Some(3));
        assert_eq!(amount.min, Some(1));
        assert_eq!(amount.max, Some(7));
        assert_eq!(amount.message.as_deref(), Some("Choose payment amount"));
        assert_eq!(view.messages, Some(list_node));
    }

    #[test]
    fn projects_card_view_fields_across_java_class_hierarchy() {
        let mut builder = GraphBuilder::new();
        let base_class = builder.reserve_class().unwrap();
        let mut base_descriptor = descriptor(
            "mage.view.SimpleCardView",
            &[
                ClassField {
                    name: "gameObject".into(),
                    type_code: b'Z',
                    signature: None,
                },
                ClassField {
                    name: "cardNumber".into(),
                    type_code: b'L',
                    signature: Some("Ljava/lang/String;".into()),
                },
            ],
        );
        base_descriptor.serial_version_uid = -7_153_408_484_438_866_000;
        builder.define_class(base_class, base_descriptor).unwrap();

        let mut card_descriptor = descriptor(
            "mage.view.CardView",
            &[
                ClassField {
                    name: "name".into(),
                    type_code: b'L',
                    signature: Some("Ljava/lang/String;".into()),
                },
                ClassField {
                    name: "manaValue".into(),
                    type_code: b'I',
                    signature: None,
                },
                ClassField {
                    name: "canAttack".into(),
                    type_code: b'Z',
                    signature: None,
                },
                ClassField {
                    name: "zone".into(),
                    type_code: b'L',
                    signature: Some("Lmage/constants/Zone;".into()),
                },
            ],
        );
        card_descriptor.superclass = Some(base_class);
        let card_class = builder.add_class(card_descriptor).unwrap();

        let card_number = add_string(&mut builder, "001");
        let name = add_string(&mut builder, "Skyknight");
        let zone = add_string(&mut builder, "BATTLEFIELD");
        let card_node = builder.reserve_node().unwrap();
        builder
            .define_node(
                card_node,
                ValueNode::Object {
                    class_data: vec![
                        ClassData {
                            class: base_class,
                            fields: vec![
                                FieldValue::Primitive(PrimitiveValue::Boolean(true)),
                                FieldValue::Reference(Some(card_number)),
                            ],
                            custom_data: vec![],
                        },
                        ClassData {
                            class: card_class,
                            fields: vec![
                                FieldValue::Reference(Some(name)),
                                FieldValue::Primitive(PrimitiveValue::Int(3)),
                                FieldValue::Primitive(PrimitiveValue::Boolean(true)),
                                FieldValue::Reference(Some(zone)),
                            ],
                            custom_data: vec![],
                        },
                    ],
                },
            )
            .unwrap();

        let graph = builder.finish().unwrap();
        let view = project_card_view(&graph, card_node).unwrap();
        assert_eq!(view.class_name.as_deref(), Some("mage.view.CardView"));
        assert_eq!(view.game_object, Some(true));
        assert_eq!(view.card_number.as_deref(), Some("001"));
        assert_eq!(view.name.as_deref(), Some("Skyknight"));
        assert_eq!(view.mana_value, Some(3));
        assert_eq!(view.can_attack, Some(true));
        assert_eq!(view.zone.as_deref(), Some("BATTLEFIELD"));
        assert_eq!(view.permanent, None);
    }

    #[test]
    fn projects_ability_and_stack_ability_source_cards() {
        let mut builder = GraphBuilder::new();
        let simple_class = builder
            .add_class(descriptor("mage.view.SimpleCardView", &[]))
            .unwrap();
        let mut card_descriptor = descriptor(
            "mage.view.CardView",
            &[
                ClassField {
                    name: "name".into(),
                    type_code: b'L',
                    signature: Some("Ljava/lang/String;".into()),
                },
                ClassField {
                    name: "displayName".into(),
                    type_code: b'L',
                    signature: Some("Ljava/lang/String;".into()),
                },
                ClassField {
                    name: "faceDown".into(),
                    type_code: b'Z',
                    signature: None,
                },
                ClassField {
                    name: "imageFileName".into(),
                    type_code: b'L',
                    signature: Some("Ljava/lang/String;".into()),
                },
            ],
        );
        card_descriptor.superclass = Some(simple_class);
        let card_class = builder.add_class(card_descriptor).unwrap();

        let mut ability_descriptor = descriptor(
            "mage.view.AbilityView",
            &[
                ClassField {
                    name: "sourceCard".into(),
                    type_code: b'L',
                    signature: Some("Lmage/view/CardView;".into()),
                },
                ClassField {
                    name: "sourceName".into(),
                    type_code: b'L',
                    signature: Some("Ljava/lang/String;".into()),
                },
            ],
        );
        ability_descriptor.superclass = Some(card_class);
        let ability_class = builder.add_class(ability_descriptor).unwrap();

        let mut stack_descriptor = descriptor(
            "mage.view.StackAbilityView",
            &[ClassField {
                name: "sourceCard".into(),
                type_code: b'L',
                signature: Some("Lmage/view/CardView;".into()),
            }],
        );
        stack_descriptor.superclass = Some(card_class);
        let stack_class = builder.add_class(stack_descriptor).unwrap();

        let source_name = add_string(&mut builder, "Skyknight source");
        let source_display = add_string(&mut builder, "Skyknight");
        let source_image = add_string(&mut builder, "MKM-001.jpg");
        let source_card = builder.reserve_node().unwrap();
        builder
            .define_node(
                source_card,
                ValueNode::Object {
                    class_data: vec![
                        ClassData {
                            class: simple_class,
                            fields: vec![],
                            custom_data: vec![],
                        },
                        ClassData {
                            class: card_class,
                            fields: vec![
                                FieldValue::Reference(Some(source_name)),
                                FieldValue::Reference(Some(source_display)),
                                FieldValue::Primitive(PrimitiveValue::Boolean(false)),
                                FieldValue::Reference(Some(source_image)),
                            ],
                            custom_data: vec![],
                        },
                    ],
                },
            )
            .unwrap();

        let ability_name = add_string(&mut builder, "Skyknight source");
        let ability_node = builder.reserve_node().unwrap();
        builder
            .define_node(
                ability_node,
                ValueNode::Object {
                    class_data: vec![
                        ClassData {
                            class: simple_class,
                            fields: vec![],
                            custom_data: vec![],
                        },
                        ClassData {
                            class: card_class,
                            fields: vec![
                                FieldValue::Reference(None),
                                FieldValue::Reference(None),
                                FieldValue::Primitive(PrimitiveValue::Boolean(false)),
                                FieldValue::Reference(None),
                            ],
                            custom_data: vec![],
                        },
                        ClassData {
                            class: ability_class,
                            fields: vec![
                                FieldValue::Reference(Some(source_card)),
                                FieldValue::Reference(Some(ability_name)),
                            ],
                            custom_data: vec![],
                        },
                    ],
                },
            )
            .unwrap();

        let stack_node = builder.reserve_node().unwrap();
        builder
            .define_node(
                stack_node,
                ValueNode::Object {
                    class_data: vec![
                        ClassData {
                            class: simple_class,
                            fields: vec![],
                            custom_data: vec![],
                        },
                        ClassData {
                            class: card_class,
                            fields: vec![
                                FieldValue::Reference(None),
                                FieldValue::Reference(None),
                                FieldValue::Primitive(PrimitiveValue::Boolean(false)),
                                FieldValue::Reference(None),
                            ],
                            custom_data: vec![],
                        },
                        ClassData {
                            class: stack_class,
                            fields: vec![FieldValue::Reference(Some(source_card))],
                            custom_data: vec![],
                        },
                    ],
                },
            )
            .unwrap();

        let graph = builder.finish().unwrap();
        let ability = project_card_view(&graph, ability_node).unwrap();
        assert_eq!(ability.class_name.as_deref(), Some("mage.view.AbilityView"));
        assert_eq!(ability.ability_source_card, Some(source_card));
        assert_eq!(ability.ability_source_name.as_deref(), Some("Skyknight source"));
        let source = ability.ability_source_card_typed.as_ref().unwrap();
        assert_eq!(source.node, source_card);
        assert_eq!(source.class_name.as_deref(), Some("mage.view.CardView"));
        assert_eq!(source.name.as_deref(), Some("Skyknight source"));
        assert_eq!(source.display_name.as_deref(), Some("Skyknight"));
        assert_eq!(source.face_down, Some(false));
        assert_eq!(source.image_file_name.as_deref(), Some("MKM-001.jpg"));

        let stack = project_card_view(&graph, stack_node).unwrap();
        assert_eq!(stack.class_name.as_deref(), Some("mage.view.StackAbilityView"));
        assert_eq!(stack.ability_source_card, Some(source_card));
        assert_eq!(stack.ability_source_name, None);
        assert_eq!(
            stack.ability_source_card_typed.as_ref().unwrap().display_name.as_deref(),
            Some("Skyknight")
        );
    }

    #[test]
    fn projects_card_view_split_metadata_counters_and_uuid_collections() {
        let mut builder = GraphBuilder::new();

        let simple_class = builder
            .add_class(descriptor(
                "mage.view.SimpleCardView",
                &[
                    ClassField {
                        name: "gameObject".into(),
                        type_code: b'Z',
                        signature: None,
                    },
                    ClassField {
                        name: "cardNumber".into(),
                        type_code: b'L',
                        signature: Some("Ljava/lang/String;".into()),
                    },
                ],
            ))
            .unwrap();

        let card_fields = [
            ("leftSplitName", b'L', Some("Ljava/lang/String;")),
            ("leftSplitRules", b'L', Some("Ljava/util/List;")),
            ("leftSplitCostsStr", b'L', Some("Ljava/util/List;")),
            ("leftSplitTypeLine", b'L', Some("Ljava/lang/String;")),
            ("manaCostLeftStr", b'L', Some("Ljava/util/List;")),
            ("manaCostRightStr", b'L', Some("Ljava/util/List;")),
            ("rightSplitName", b'L', Some("Ljava/lang/String;")),
            ("rightSplitRules", b'L', Some("Ljava/util/List;")),
            ("rightSplitCostsStr", b'L', Some("Ljava/util/List;")),
            ("rightSplitTypeLine", b'L', Some("Ljava/lang/String;")),
            ("rightSplitSpellType", b'L', Some("Ljava/lang/String;")),
            ("startingDefense", b'L', Some("Ljava/lang/String;")),
            ("startingLoyalty", b'L', Some("Ljava/lang/String;")),
            ("frameStyle", b'L', Some("Lmage/cards/FrameStyle;")),
            ("mageObjectType", b'L', Some("Lmage/constants/MageObjectType;")),
            ("counters", b'L', Some("Ljava/util/List;")),
            ("targets", b'L', Some("Ljava/util/List;")),
            ("bandedCards", b'L', Some("Ljava/util/List;")),
            ("pairedCard", b'L', Some("Ljava/util/UUID;")),
            ("parentId", b'L', Some("Ljava/util/UUID;")),
            ("ability", b'L', Some("Lmage/view/CardView;")),
            ("artRect", b'L', Some("Lmage/cards/ArtRect;")),
            ("cardIcons", b'L', Some("Ljava/util/List;")),
            ("frameColor", b'L', Some("Lmage/ObjectColor;")),
            ("originalPower", b'L', Some("Lmage/MageInt;")),
            ("originalToughness", b'L', Some("Lmage/MageInt;")),
            ("originalColorIdentity", b'L', Some("Ljava/lang/String;")),
            ("subTypes", b'L', Some("Lmage/util/SubTypes;")),
        ]
        .map(|(name, type_code, signature)| ClassField {
            name: name.into(),
            type_code,
            signature: signature.map(str::to_owned),
        });
        let mut card_descriptor = descriptor("mage.view.CardView", &card_fields);
        card_descriptor.superclass = Some(simple_class);
        let card_class = builder.add_class(card_descriptor).unwrap();

        let permanent_fields = [
            ("damage", b'I', None),
            ("tapped", b'Z', None),
            ("attachedTo", b'L', Some("Ljava/util/UUID;")),
            ("attachments", b'L', Some("Ljava/util/List;")),
            ("mutateView", b'L', Some("Lmage/view/MutateView;")),
            ("original", b'L', Some("Lmage/view/CardView;")),
        ]
        .map(|(name, type_code, signature)| ClassField {
            name: name.into(),
            type_code,
            signature: signature.map(str::to_owned),
        });
        let mut permanent_descriptor = descriptor("mage.view.PermanentView", &permanent_fields);
        permanent_descriptor.superclass = Some(card_class);
        let permanent_class = builder.add_class(permanent_descriptor).unwrap();

        let uuid_class = builder
            .add_class(descriptor(
                "java.util.UUID",
                &[
                    ClassField {
                        name: "mostSigBits".into(),
                        type_code: b'J',
                        signature: None,
                    },
                    ClassField {
                        name: "leastSigBits".into(),
                        type_code: b'J',
                        signature: None,
                    },
                ],
            ))
            .unwrap();
        let string_array_class = builder
            .add_class(descriptor("[Ljava.lang.String;", &[]))
            .unwrap();
        let uuid_array_class = builder
            .add_class(descriptor("[Ljava.util.UUID;", &[]))
            .unwrap();
        let counter_array_class = builder
            .add_class(descriptor("[Lmage.view.CounterView;", &[]))
            .unwrap();
        let counter_class = builder
            .add_class(descriptor(
                "mage.view.CounterView",
                &[
                    ClassField {
                        name: "count".into(),
                        type_code: b'I',
                        signature: None,
                    },
                    ClassField {
                        name: "name".into(),
                        type_code: b'L',
                        signature: Some("Ljava/lang/String;".into()),
                    },
                ],
            ))
            .unwrap();

        let card_number = add_string(&mut builder, "013");
        let left_name = add_string(&mut builder, "Fire");
        let left_rule = add_string(&mut builder, "Fire deals 2 damage.");
        let right_name = add_string(&mut builder, "Ice");
        let right_rule = add_string(&mut builder, "Tap target permanent.");
        let right_spell_type = add_string(&mut builder, "Instant");
        let left_type_line = add_string(&mut builder, "Sorcery");
        let right_type_line = add_string(&mut builder, "Instant");
        let starting_defense = add_string(&mut builder, "5");
        let starting_loyalty = add_string(&mut builder, "4");
        let left_cost = add_string(&mut builder, "{1}{R}");
        let right_cost = add_string(&mut builder, "{1}{U}");
        let frame_style = add_string(&mut builder, "MODERN");
        let mage_object_type = add_string(&mut builder, "SPELL");
        let original_identity = add_string(&mut builder, "UR");
        let opaque_ability = add_string(&mut builder, "ability-node");
        let opaque_art_rect = add_string(&mut builder, "art-rect-node");
        let opaque_icons = add_string(&mut builder, "card-icons-node");
        let opaque_frame_color = add_string(&mut builder, "frame-color-node");
        let opaque_original_power = add_string(&mut builder, "original-power-node");
        let opaque_original_toughness = add_string(&mut builder, "original-toughness-node");
        let opaque_sub_types = add_string(&mut builder, "sub-types-node");
        let opaque_mutate = add_string(&mut builder, "mutate-view-node");
        let opaque_original_card = add_string(&mut builder, "original-card-node");

        let first_uuid = add_uuid(
            &mut builder,
            uuid_class,
            0x1234_5678_9abc_def0,
            0x0fed_cba9_8765_4321,
        );
        let second_uuid = add_uuid(
            &mut builder,
            uuid_class,
            0xaaaa_aaaa_bbbb_cccc_u64 as i64,
            0xdddd_eeee_ffff_0001_u64 as i64,
        );
        let left_rules = add_reference_array(
            &mut builder,
            string_array_class,
            vec![Some(left_rule)],
        );
        let right_rules = add_reference_array(
            &mut builder,
            string_array_class,
            vec![Some(right_rule)],
        );
        let left_costs = add_reference_array(
            &mut builder,
            string_array_class,
            vec![Some(left_cost)],
        );
        let right_costs = add_reference_array(
            &mut builder,
            string_array_class,
            vec![Some(right_cost)],
        );
        let uuid_list = add_reference_array(
            &mut builder,
            uuid_array_class,
            vec![Some(first_uuid), Some(second_uuid)],
        );
        let banded_cards = add_reference_array(
            &mut builder,
            uuid_array_class,
            vec![Some(second_uuid)],
        );
        let counter_name = add_string(&mut builder, "charge");
        let counter_node = builder.reserve_node().unwrap();
        builder
            .define_node(
                counter_node,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: counter_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Int(3)),
                            FieldValue::Reference(Some(counter_name)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();
        let counters = add_reference_array(
            &mut builder,
            counter_array_class,
            vec![Some(counter_node)],
        );

        let simple_data = ClassData {
            class: simple_class,
            fields: vec![
                FieldValue::Primitive(PrimitiveValue::Boolean(true)),
                FieldValue::Reference(Some(card_number)),
            ],
            custom_data: vec![],
        };
        let card_data = ClassData {
            class: card_class,
            fields: vec![
                FieldValue::Reference(Some(left_name)),
                FieldValue::Reference(Some(left_rules)),
                FieldValue::Reference(Some(left_costs)),
                FieldValue::Reference(Some(left_type_line)),
                FieldValue::Reference(Some(left_costs)),
                FieldValue::Reference(Some(right_costs)),
                FieldValue::Reference(Some(right_name)),
                FieldValue::Reference(Some(right_rules)),
                FieldValue::Reference(Some(right_costs)),
                FieldValue::Reference(Some(right_type_line)),
                FieldValue::Reference(Some(right_spell_type)),
                FieldValue::Reference(Some(starting_defense)),
                FieldValue::Reference(Some(starting_loyalty)),
                FieldValue::Reference(Some(frame_style)),
                FieldValue::Reference(Some(mage_object_type)),
                FieldValue::Reference(Some(counters)),
                FieldValue::Reference(Some(uuid_list)),
                FieldValue::Reference(Some(banded_cards)),
                FieldValue::Reference(Some(first_uuid)),
                FieldValue::Reference(Some(second_uuid)),
                FieldValue::Reference(Some(opaque_ability)),
                FieldValue::Reference(Some(opaque_art_rect)),
                FieldValue::Reference(Some(opaque_icons)),
                FieldValue::Reference(Some(opaque_frame_color)),
                FieldValue::Reference(Some(opaque_original_power)),
                FieldValue::Reference(Some(opaque_original_toughness)),
                FieldValue::Reference(Some(original_identity)),
                FieldValue::Reference(Some(opaque_sub_types)),
            ],
            custom_data: vec![],
        };
        let permanent_data = ClassData {
            class: permanent_class,
            fields: vec![
                FieldValue::Primitive(PrimitiveValue::Int(4)),
                FieldValue::Primitive(PrimitiveValue::Boolean(true)),
                FieldValue::Reference(Some(first_uuid)),
                FieldValue::Reference(Some(uuid_list)),
                FieldValue::Reference(Some(opaque_mutate)),
                FieldValue::Reference(Some(opaque_original_card)),
            ],
            custom_data: vec![],
        };
        let card_node = builder.reserve_node().unwrap();
        builder
            .define_node(
                card_node,
                ValueNode::Object {
                    class_data: vec![simple_data, card_data, permanent_data],
                },
            )
            .unwrap();

        let graph = builder.finish().unwrap();
        let view = project_card_view(&graph, card_node).unwrap();

        assert_eq!(view.card_number.as_deref(), Some("013"));
        assert_eq!(view.left_split_name.as_deref(), Some("Fire"));
        assert_eq!(view.left_split_rules.as_ref().unwrap()[0].as_deref(), Some("Fire deals 2 damage."));
        assert_eq!(view.left_split_costs_str.as_ref().unwrap()[0].as_deref(), Some("{1}{R}"));
        assert_eq!(view.left_split_type_line.as_deref(), Some("Sorcery"));
        assert_eq!(view.right_split_name.as_deref(), Some("Ice"));
        assert_eq!(view.right_split_rules.as_ref().unwrap()[0].as_deref(), Some("Tap target permanent."));
        assert_eq!(view.right_split_spell_type.as_deref(), Some("Instant"));
        assert_eq!(view.right_split_costs_str.as_ref().unwrap()[0].as_deref(), Some("{1}{U}"));
        assert_eq!(view.right_split_type_line.as_deref(), Some("Instant"));
        assert_eq!(view.starting_defense.as_deref(), Some("5"));
        assert_eq!(view.starting_loyalty.as_deref(), Some("4"));
        assert_eq!(view.frame_style.as_deref(), Some("MODERN"));
        assert_eq!(view.mage_object_type.as_deref(), Some("SPELL"));
        assert_eq!(view.original_color_identity.as_deref(), Some("UR"));

        assert_eq!(view.target_uuids.as_ref().unwrap().len(), 2);
        assert_eq!(view.target_uuids.as_ref().unwrap()[0].as_deref(), Some("12345678-9abc-def0-0fed-cba987654321"));
        assert_eq!(view.banded_card_uuids.as_ref().unwrap().len(), 1);
        assert_eq!(view.paired_card_uuid.as_deref(), Some("12345678-9abc-def0-0fed-cba987654321"));
        assert_eq!(view.parent_id_uuid.as_deref(), Some("aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001"));

        let counters = view.counters_typed.as_ref().unwrap();
        assert_eq!(counters[0].as_ref().unwrap().count, Some(3));
        assert_eq!(counters[0].as_ref().unwrap().name.as_deref(), Some("charge"));

        assert_eq!(view.ability, Some(opaque_ability));
        assert_eq!(view.art_rect, Some(opaque_art_rect));
        assert_eq!(view.card_icons, Some(opaque_icons));
        assert_eq!(view.frame_color, Some(opaque_frame_color));
        assert_eq!(view.original_power, Some(opaque_original_power));
        assert_eq!(view.original_toughness, Some(opaque_original_toughness));
        assert_eq!(view.sub_types, Some(opaque_sub_types));

        let permanent = view.permanent.as_ref().unwrap();
        assert_eq!(permanent.damage, Some(4));
        assert_eq!(permanent.tapped, Some(true));
        assert_eq!(permanent.attached_to_uuid.as_deref(), Some("12345678-9abc-def0-0fed-cba987654321"));
        assert_eq!(permanent.attachment_uuids.as_ref().unwrap().len(), 2);
        assert_eq!(permanent.mutate_view, Some(opaque_mutate));
        assert_eq!(permanent.original, Some(opaque_original_card));
    }

    #[test]
    fn projects_choice_impl_simple_and_keyed_options_and_special_flags() {
        let mut builder = GraphBuilder::new();
        let string_array_class = builder
            .add_class(descriptor("[Ljava.lang.String;", &[]))
            .unwrap();
        let map_class = builder
            .add_class(descriptor("java.util.HashMap", &[]))
            .unwrap();
        let choice_class = builder
            .add_class(descriptor(
                "mage.choices.ChoiceImpl",
                &[
                    ClassField { name: "message".into(), type_code: b'L', signature: Some("Ljava/lang/String;".into()) },
                    ClassField { name: "subMessage".into(), type_code: b'L', signature: Some("Ljava/lang/String;".into()) },
                    ClassField { name: "required".into(), type_code: b'Z', signature: None },
                    ClassField { name: "chosenNormal".into(), type_code: b'Z', signature: None },
                    ClassField { name: "chosenSpecial".into(), type_code: b'Z', signature: None },
                    ClassField { name: "choices".into(), type_code: b'L', signature: Some("Ljava/util/Set;".into()) },
                    ClassField { name: "keyChoices".into(), type_code: b'L', signature: Some("Ljava/util/Map;".into()) },
                    ClassField { name: "searchEnabled".into(), type_code: b'Z', signature: None },
                    ClassField { name: "searchText".into(), type_code: b'L', signature: Some("Ljava/lang/String;".into()) },
                    ClassField { name: "hintType".into(), type_code: b'L', signature: Some("Lmage/choices/ChoiceHintType;".into()) },
                    ClassField { name: "specialEnabled".into(), type_code: b'Z', signature: None },
                    ClassField { name: "specialCanBeEmpty".into(), type_code: b'Z', signature: None },
                    ClassField { name: "specialText".into(), type_code: b'L', signature: Some("Ljava/lang/String;".into()) },
                    ClassField { name: "specialHint".into(), type_code: b'L', signature: Some("Ljava/lang/String;".into()) },
                    ClassField { name: "manaColorChoice".into(), type_code: b'Z', signature: None },
                    ClassField { name: "choice".into(), type_code: b'L', signature: Some("Ljava/lang/String;".into()) },
                    ClassField { name: "choiceKey".into(), type_code: b'L', signature: Some("Ljava/lang/String;".into()) },
                    ClassField { name: "sortData".into(), type_code: b'L', signature: Some("Ljava/util/Map;".into()) },
                    ClassField { name: "hintData".into(), type_code: b'L', signature: Some("Ljava/util/Map;".into()) },
                ],
            ))
            .unwrap();

        let message = add_string(&mut builder, "Choose a mode");
        let sub_message = add_string(&mut builder, "Optional action");
        let draw = add_string(&mut builder, "Draw");
        let discard = add_string(&mut builder, "Discard");
        let search_text = add_string(&mut builder, "Search");
        let special_text = add_string(&mut builder, "Special");
        let special_hint = add_string(&mut builder, "Choose a special action");
        let selected = add_string(&mut builder, "Draw");
        let selected_key = add_string(&mut builder, "left");
        let choices = add_reference_array(
            &mut builder,
            string_array_class,
            vec![Some(draw), Some(discard)],
        );
        let key = add_string(&mut builder, "left");
        let label = add_string(&mut builder, "Left option");
        let key_choices = builder.reserve_node().unwrap();
        builder
            .define_node(
                key_choices,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: map_class,
                        fields: vec![],
                        custom_data: vec![
                            CustomData::Block(vec![0, 0, 0, 1]),
                            CustomData::Value(key),
                            CustomData::Value(label),
                        ],
                    }],
                },
            )
            .unwrap();
        let integer_class = builder
            .add_class(descriptor(
                "java.lang.Integer",
                &[ClassField { name: "value".into(), type_code: b'I', signature: None }],
            ))
            .unwrap();
        let sort_value = builder.reserve_node().unwrap();
        builder
            .define_node(
                sort_value,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: integer_class,
                        fields: vec![FieldValue::Primitive(PrimitiveValue::Int(4))],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();
        let sort_data = builder.reserve_node().unwrap();
        builder
            .define_node(
                sort_data,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: map_class,
                        fields: vec![],
                        custom_data: vec![
                            CustomData::Block(vec![0, 0, 0, 1]),
                            CustomData::Value(key),
                            CustomData::Value(sort_value),
                        ],
                    }],
                },
            )
            .unwrap();

        let mut array_list_descriptor = descriptor("java.util.ArrayList", &[]);
        array_list_descriptor.flags = 0x03;
        let array_list_class = builder.add_class(array_list_descriptor).unwrap();
        let hint_key = add_string(&mut builder, "specialHint");
        let hint_one = add_string(&mut builder, "Choose wisely");
        let hint_two = add_string(&mut builder, "This action is optional");
        let hint_values = builder.reserve_node().unwrap();
        builder
            .define_node(
                hint_values,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: array_list_class,
                        fields: vec![],
                        custom_data: vec![
                            CustomData::Block(vec![0, 0, 0, 2]),
                            CustomData::Value(hint_one),
                            CustomData::Value(hint_two),
                        ],
                    }],
                },
            )
            .unwrap();
        let hint_data = builder.reserve_node().unwrap();
        builder
            .define_node(
                hint_data,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: map_class,
                        fields: vec![],
                        custom_data: vec![
                            CustomData::Block(vec![0, 0, 0, 1]),
                            CustomData::Value(hint_key),
                            CustomData::Value(hint_values),
                        ],
                    }],
                },
            )
            .unwrap();

        let choice_node = builder.reserve_node().unwrap();
        builder
            .define_node(
                choice_node,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: choice_class,
                        fields: vec![
                            FieldValue::Reference(Some(message)),
                            FieldValue::Reference(Some(sub_message)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(false)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(true)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(false)),
                            FieldValue::Reference(Some(choices)),
                            FieldValue::Reference(Some(key_choices)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(true)),
                            FieldValue::Reference(Some(search_text)),
                            FieldValue::Reference(None),
                            FieldValue::Primitive(PrimitiveValue::Boolean(true)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(true)),
                            FieldValue::Reference(Some(special_text)),
                            FieldValue::Reference(Some(special_hint)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(false)),
                            FieldValue::Reference(Some(selected)),
                            FieldValue::Reference(Some(selected_key)),
                            FieldValue::Reference(Some(sort_data)),
                            FieldValue::Reference(Some(hint_data)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let graph = builder.finish().unwrap();
        let choice = project_choice(&graph, choice_node).unwrap();
        assert_eq!(choice.class_name.as_deref(), Some("mage.choices.ChoiceImpl"));
        assert_eq!(choice.message.as_deref(), Some("Choose a mode"));
        assert_eq!(choice.sub_message.as_deref(), Some("Optional action"));
        assert_eq!(choice.required, Some(false));
        assert_eq!(choice.chosen_normal, Some(true));
        assert_eq!(choice.chosen_special, Some(false));
        assert_eq!(choice.choices.as_ref().unwrap()[0].as_deref(), Some("Draw"));
        assert_eq!(choice.choices.as_ref().unwrap()[1].as_deref(), Some("Discard"));
        assert_eq!(choice.key_choices.as_ref().unwrap()[0].key_text.as_deref(), Some("left"));
        assert_eq!(choice.key_choices.as_ref().unwrap()[0].value_string.as_deref(), Some("Left option"));
        assert_eq!(choice.search_enabled, Some(true));
        assert_eq!(choice.search_text.as_deref(), Some("Search"));
        assert_eq!(choice.special_enabled, Some(true));
        assert_eq!(choice.special_can_be_empty, Some(true));
        assert_eq!(choice.special_text.as_deref(), Some("Special"));
        assert_eq!(choice.special_hint.as_deref(), Some("Choose a special action"));
        assert_eq!(choice.mana_color_choice, Some(false));
        assert_eq!(choice.selected_choice.as_deref(), Some("Draw"));
        assert_eq!(choice.selected_choice_key.as_deref(), Some("left"));
        assert_eq!(choice.sort_data_node, Some(sort_data));
        assert_eq!(choice.sort_data.as_ref().unwrap()[0].key_text.as_deref(), Some("left"));
        assert_eq!(choice.sort_data.as_ref().unwrap()[0].value_integer, Some(4));
        assert_eq!(choice.hint_data_node, Some(hint_data));
        assert_eq!(choice.hint_data.as_ref().unwrap()[0].key_text.as_deref(), Some("specialHint"));
        assert_eq!(
            choice.hint_data.as_ref().unwrap()[0].value_strings,
            Some(vec![Some("Choose wisely".to_owned()), Some("This action is optional".to_owned())])
        );
    }

    #[test]
    fn projects_cards_view_map_entries_in_linked_hash_map_order() {
        let mut builder = GraphBuilder::new();
        let base_class = builder.reserve_class().unwrap();
        builder
            .define_class(
                base_class,
                descriptor(
                    "mage.view.SimpleCardView",
                    &[ClassField {
                        name: "cardNumber".into(),
                        type_code: b'L',
                        signature: Some("Ljava/lang/String;".into()),
                    }],
                ),
            )
            .unwrap();
        let mut card_descriptor = descriptor(
            "mage.view.CardView",
            &[ClassField {
                name: "name".into(),
                type_code: b'L',
                signature: Some("Ljava/lang/String;".into()),
            }],
        );
        card_descriptor.superclass = Some(base_class);
        let card_class = builder.add_class(card_descriptor).unwrap();

        let card_number = add_string(&mut builder, "010");
        let card_name = add_string(&mut builder, "Sample Card");
        let card_node = builder.reserve_node().unwrap();
        builder
            .define_node(
                card_node,
                ValueNode::Object {
                    class_data: vec![
                        ClassData {
                            class: base_class,
                            fields: vec![FieldValue::Reference(Some(card_number))],
                            custom_data: vec![],
                        },
                        ClassData {
                            class: card_class,
                            fields: vec![FieldValue::Reference(Some(card_name))],
                            custom_data: vec![],
                        },
                    ],
                },
            )
            .unwrap();

        let uuid_class = builder
            .add_class(descriptor(
                "java.util.UUID",
                &[
                    ClassField {
                        name: "mostSigBits".into(),
                        type_code: b'J',
                        signature: None,
                    },
                    ClassField {
                        name: "leastSigBits".into(),
                        type_code: b'J',
                        signature: None,
                    },
                ],
            ))
            .unwrap();
        let key = builder.reserve_node().unwrap();
        builder
            .define_node(
                key,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: uuid_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Long(0x1234_5678_9abc_def0)),
                            FieldValue::Primitive(PrimitiveValue::Long(0x0fed_cba9_8765_4321)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let mut hash_map = descriptor("java.util.HashMap", &[]);
        hash_map.flags = 0x03;
        let hash_map_class = builder.add_class(hash_map).unwrap();
        let mut linked_map = descriptor("java.util.LinkedHashMap", &[]);
        linked_map.superclass = Some(hash_map_class);
        linked_map.flags = 0x02;
        let linked_map_class = builder.add_class(linked_map).unwrap();
        let mut cards_view = descriptor("mage.view.CardsView", &[]);
        cards_view.superclass = Some(linked_map_class);
        let cards_view_class = builder.add_class(cards_view).unwrap();

        let cards_node = builder.reserve_node().unwrap();
        builder
            .define_node(
                cards_node,
                ValueNode::Object {
                    class_data: vec![
                        ClassData {
                            class: hash_map_class,
                            fields: vec![],
                            custom_data: vec![
                                CustomData::Block(vec![0, 0, 0, 1]),
                                CustomData::Value(key),
                                CustomData::Value(card_node),
                            ],
                        },
                        ClassData {
                            class: linked_map_class,
                            fields: vec![],
                            custom_data: vec![],
                        },
                        ClassData {
                            class: cards_view_class,
                            fields: vec![],
                            custom_data: vec![],
                        },
                    ],
                },
            )
            .unwrap();

        let graph = builder.finish().unwrap();
        let cards = project_cards_view(&graph, cards_node).unwrap();
        assert_eq!(cards.entries.len(), 1);
        assert_eq!(cards.entries[0].key_node, Some(key));
        assert_eq!(
            cards.entries[0].key_uuid.as_deref(),
            Some("12345678-9abc-def0-0fed-cba987654321")
        );
        assert_eq!(cards.entries[0].card_node, Some(card_node));
        let card = cards.entries[0].card.as_ref().unwrap();
        assert_eq!(card.card_number.as_deref(), Some("010"));
        assert_eq!(card.name.as_deref(), Some("Sample Card"));
    }

    #[test]
    fn projects_simple_card_maps_and_draft_pick_suggestions() {
        let mut builder = GraphBuilder::new();
        let card_number = add_string(&mut builder, "013");
        let set_code = add_string(&mut builder, "M21");
        let suggestion_info = add_string(&mut builder, "Best pick");
        let suggestion_source = add_string(&mut builder, "ranker");

        let uuid_class = builder
            .add_class(descriptor(
                "java.util.UUID",
                &[
                    ClassField {
                        name: "mostSigBits".into(),
                        type_code: b'J',
                        signature: None,
                    },
                    ClassField {
                        name: "leastSigBits".into(),
                        type_code: b'J',
                        signature: None,
                    },
                ],
            ))
            .unwrap();
        let card_id = builder.reserve_node().unwrap();
        builder
            .define_node(
                card_id,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: uuid_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Long(0x1234_5678_9abc_def0)),
                            FieldValue::Primitive(PrimitiveValue::Long(0x0fed_cba9_8765_4321)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let simple_card_class = builder
            .add_class(descriptor(
                "mage.view.SimpleCardView",
                &[
                    ClassField {
                        name: "gameObject".into(),
                        type_code: b'Z',
                        signature: None,
                    },
                    ClassField {
                        name: "isChoosable".into(),
                        type_code: b'Z',
                        signature: None,
                    },
                    ClassField {
                        name: "isSelected".into(),
                        type_code: b'Z',
                        signature: None,
                    },
                    ClassField {
                        name: "usesVariousArt".into(),
                        type_code: b'Z',
                        signature: None,
                    },
                    ClassField {
                        name: "cardNumber".into(),
                        type_code: b'L',
                        signature: Some("Ljava/lang/String;".into()),
                    },
                    ClassField {
                        name: "expansionSetCode".into(),
                        type_code: b'L',
                        signature: Some("Ljava/lang/String;".into()),
                    },
                    ClassField {
                        name: "id".into(),
                        type_code: b'L',
                        signature: Some("Ljava/util/UUID;".into()),
                    },
                    ClassField {
                        name: "playableStats".into(),
                        type_code: b'L',
                        signature: Some("Lmage/players/PlayableObjectStats;".into()),
                    },
                ],
            ))
            .unwrap();
        let simple_card = builder.reserve_node().unwrap();
        builder
            .define_node(
                simple_card,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: simple_card_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Boolean(true)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(true)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(false)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(false)),
                            FieldValue::Reference(Some(card_number)),
                            FieldValue::Reference(Some(set_code)),
                            FieldValue::Reference(Some(card_id)),
                            FieldValue::Reference(None),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let mut hash_map_descriptor = descriptor("java.util.HashMap", &[]);
        hash_map_descriptor.flags = 0x03;
        let hash_map_class = builder.add_class(hash_map_descriptor).unwrap();
        let mut linked_map_descriptor = descriptor("java.util.LinkedHashMap", &[]);
        linked_map_descriptor.flags = 0x02;
        linked_map_descriptor.superclass = Some(hash_map_class);
        let linked_map_class = builder.add_class(linked_map_descriptor).unwrap();
        let mut simple_cards_descriptor = descriptor("mage.view.SimpleCardsView", &[]);
        simple_cards_descriptor.superclass = Some(linked_map_class);
        let simple_cards_class = builder.add_class(simple_cards_descriptor).unwrap();
        let simple_cards = builder.reserve_node().unwrap();
        builder
            .define_node(
                simple_cards,
                ValueNode::Object {
                    class_data: vec![
                        ClassData {
                            class: hash_map_class,
                            fields: vec![],
                            custom_data: vec![
                                CustomData::Block(vec![0, 0, 0, 1]),
                                CustomData::Value(card_id),
                                CustomData::Value(simple_card),
                            ],
                        },
                        ClassData {
                            class: linked_map_class,
                            fields: vec![],
                            custom_data: vec![],
                        },
                        ClassData {
                            class: simple_cards_class,
                            fields: vec![],
                            custom_data: vec![],
                        },
                    ],
                },
            )
            .unwrap();

        let suggest_class = builder
            .add_class(descriptor(
                "mage.game.draft.DraftPickSuggest",
                &[
                    ClassField {
                        name: "rank".into(),
                        type_code: b'I',
                        signature: None,
                    },
                    ClassField {
                        name: "cardId".into(),
                        type_code: b'L',
                        signature: Some("Ljava/util/UUID;".into()),
                    },
                    ClassField {
                        name: "info".into(),
                        type_code: b'L',
                        signature: Some("Ljava/lang/String;".into()),
                    },
                    ClassField {
                        name: "source".into(),
                        type_code: b'L',
                        signature: Some("Ljava/lang/String;".into()),
                    },
                ],
            ))
            .unwrap();
        let suggest = builder.reserve_node().unwrap();
        builder
            .define_node(
                suggest,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: suggest_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Int(1)),
                            FieldValue::Reference(Some(card_id)),
                            FieldValue::Reference(Some(suggestion_info)),
                            FieldValue::Reference(Some(suggestion_source)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();
        let list_class = builder
            .add_class(descriptor("java.util.ArrayList", &[]))
            .unwrap();
        let suggestions = builder.reserve_node().unwrap();
        builder
            .define_node(
                suggestions,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: list_class,
                        fields: vec![],
                        custom_data: vec![
                            CustomData::Block(vec![0, 0, 0, 1]),
                            CustomData::Value(suggest),
                        ],
                    }],
                },
            )
            .unwrap();

        let pick_class = builder
            .add_class(descriptor(
                "mage.view.DraftPickView",
                &[
                    ClassField {
                        name: "picking".into(),
                        type_code: b'Z',
                        signature: None,
                    },
                    ClassField {
                        name: "timeout".into(),
                        type_code: b'I',
                        signature: None,
                    },
                    ClassField {
                        name: "booster".into(),
                        type_code: b'L',
                        signature: Some("Lmage/view/SimpleCardsView;".into()),
                    },
                    ClassField {
                        name: "pickSuggests".into(),
                        type_code: b'L',
                        signature: Some("Ljava/util/List;".into()),
                    },
                    ClassField {
                        name: "picks".into(),
                        type_code: b'L',
                        signature: Some("Lmage/view/SimpleCardsView;".into()),
                    },
                ],
            ))
            .unwrap();
        let pick = builder.reserve_node().unwrap();
        builder
            .define_node(
                pick,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: pick_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Boolean(true)),
                            FieldValue::Primitive(PrimitiveValue::Int(15)),
                            FieldValue::Reference(Some(simple_cards)),
                            FieldValue::Reference(Some(suggestions)),
                            FieldValue::Reference(Some(simple_cards)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let graph = builder.finish().unwrap();
        let view = project_draft_pick_view(&graph, pick).unwrap();
        assert_eq!(view.picking, Some(true));
        let booster = view.booster_typed.as_ref().unwrap();
        assert_eq!(
            booster.entries[0].key_uuid.as_deref(),
            Some("12345678-9abc-def0-0fed-cba987654321")
        );
        let projected_card = booster.entries[0].card.as_ref().unwrap();
        assert_eq!(projected_card.card_number.as_deref(), Some("013"));
        assert_eq!(projected_card.expansion_set_code.as_deref(), Some("M21"));
        let suggestion = view.pick_suggests_typed.as_ref().unwrap()[0]
            .as_ref()
            .unwrap();
        assert_eq!(suggestion.rank, Some(1));
        assert_eq!(suggestion.info.as_deref(), Some("Best pick"));
        assert_eq!(suggestion.source.as_deref(), Some("ranker"));
        assert_eq!(
            suggestion.card_id_uuid.as_deref(),
            Some("12345678-9abc-def0-0fed-cba987654321")
        );
    }

    #[test]
    fn projects_ability_picker_uuid_choices_and_keeps_raw_map() {
        let mut builder = GraphBuilder::new();
        let uuid_class = builder
            .add_class(descriptor(
                "java.util.UUID",
                &[
                    ClassField {
                        name: "mostSigBits".into(),
                        type_code: b'J',
                        signature: None,
                    },
                    ClassField {
                        name: "leastSigBits".into(),
                        type_code: b'J',
                        signature: None,
                    },
                ],
            ))
            .unwrap();
        let choice_id = builder.reserve_node().unwrap();
        builder
            .define_node(
                choice_id,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: uuid_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Long(0x1234_5678_9abc_def0)),
                            FieldValue::Primitive(PrimitiveValue::Long(0x0fed_cba9_8765_4321)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();
        let choice_label = add_string(&mut builder, "Flying");
        let mut map_descriptor = descriptor("java.util.HashMap", &[]);
        map_descriptor.flags = 0x03;
        let map_class = builder.add_class(map_descriptor).unwrap();
        let choices = builder.reserve_node().unwrap();
        builder
            .define_node(
                choices,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: map_class,
                        fields: vec![],
                        custom_data: vec![
                            CustomData::Block(vec![0, 0, 0, 1]),
                            CustomData::Value(choice_id),
                            CustomData::Value(choice_label),
                        ],
                    }],
                },
            )
            .unwrap();

        let game_phase = add_string(&mut builder, "COMBAT");
        let game_step = add_string(&mut builder, "DECLARE_ATTACKERS");
        let active_player = add_string(&mut builder, "Alice");
        let priority_player = add_string(&mut builder, "Bob");
        let game_class = builder
            .add_class(descriptor(
                "mage.view.GameView",
                &[
                    ClassField {
                        name: "turn".into(),
                        type_code: b'I',
                        signature: None,
                    },
                    ClassField {
                        name: "phase".into(),
                        type_code: b'L',
                        signature: Some("Lmage/constants/TurnPhase;".into()),
                    },
                    ClassField {
                        name: "step".into(),
                        type_code: b'L',
                        signature: Some("Lmage/constants/PhaseStep;".into()),
                    },
                    ClassField {
                        name: "activePlayerName".into(),
                        type_code: b'L',
                        signature: Some("Ljava/lang/String;".into()),
                    },
                    ClassField {
                        name: "priorityPlayerName".into(),
                        type_code: b'L',
                        signature: Some("Ljava/lang/String;".into()),
                    },
                ],
            ))
            .unwrap();
        let game_view = builder.reserve_node().unwrap();
        builder
            .define_node(
                game_view,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: game_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Int(17)),
                            FieldValue::Reference(Some(game_phase)),
                            FieldValue::Reference(Some(game_step)),
                            FieldValue::Reference(Some(active_player)),
                            FieldValue::Reference(Some(priority_player)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let message_text = add_string(&mut builder, "Choose an ability");
        let ability_class = builder
            .add_class(descriptor(
                "mage.view.AbilityPickerView",
                &[
                    ClassField {
                        name: "choices".into(),
                        type_code: b'L',
                        signature: Some("Ljava/util/Map;".into()),
                    },
                    ClassField {
                        name: "gameView".into(),
                        type_code: b'L',
                        signature: Some("Lmage/view/GameView;".into()),
                    },
                    ClassField {
                        name: "message".into(),
                        type_code: b'L',
                        signature: Some("Ljava/lang/String;".into()),
                    },
                ],
            ))
            .unwrap();
        let ability_picker = builder.reserve_node().unwrap();
        builder
            .define_node(
                ability_picker,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: ability_class,
                        fields: vec![
                            FieldValue::Reference(Some(choices)),
                            FieldValue::Reference(Some(game_view)),
                            FieldValue::Reference(Some(message_text)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let graph = builder.finish().unwrap();
        let view = project_ability_picker(&graph, ability_picker).unwrap();
        assert_eq!(view.choices, Some(choices));
        let choice = &view.choices_typed.as_ref().unwrap()[0];
        assert_eq!(
            choice.id_uuid.as_deref(),
            Some("12345678-9abc-def0-0fed-cba987654321")
        );
        assert_eq!(choice.label.as_deref(), Some("Flying"));
        assert_eq!(view.game_view, Some(game_view));
        let game = view.game_view_typed.as_ref().unwrap();
        assert_eq!(game.turn, Some(17));
        assert_eq!(game.phase.as_deref(), Some("COMBAT"));
        assert_eq!(game.step.as_deref(), Some("DECLARE_ATTACKERS"));
        assert_eq!(game.active_player_name.as_deref(), Some("Alice"));
        assert_eq!(game.priority_player_name.as_deref(), Some("Bob"));
    }

    #[test]
    fn projects_opponent_and_watched_hands_with_player_names() {
        let mut builder = GraphBuilder::new();
        let player_name = add_string(&mut builder, "Opponent");
        let card_number = add_string(&mut builder, "001");
        let set_code = add_string(&mut builder, "M21");

        let uuid_class = builder
            .add_class(descriptor(
                "java.util.UUID",
                &[
                    ClassField {
                        name: "mostSigBits".into(),
                        type_code: b'J',
                        signature: None,
                    },
                    ClassField {
                        name: "leastSigBits".into(),
                        type_code: b'J',
                        signature: None,
                    },
                ],
            ))
            .unwrap();
        let card_id = builder.reserve_node().unwrap();
        builder
            .define_node(
                card_id,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: uuid_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Long(0x1234_5678_9abc_def0)),
                            FieldValue::Primitive(PrimitiveValue::Long(0x0fed_cba9_8765_4321)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let simple_card_class = builder
            .add_class(descriptor(
                "mage.view.SimpleCardView",
                &[
                    ClassField {
                        name: "gameObject".into(),
                        type_code: b'Z',
                        signature: None,
                    },
                    ClassField {
                        name: "isChoosable".into(),
                        type_code: b'Z',
                        signature: None,
                    },
                    ClassField {
                        name: "isSelected".into(),
                        type_code: b'Z',
                        signature: None,
                    },
                    ClassField {
                        name: "usesVariousArt".into(),
                        type_code: b'Z',
                        signature: None,
                    },
                    ClassField {
                        name: "cardNumber".into(),
                        type_code: b'L',
                        signature: Some("Ljava/lang/String;".into()),
                    },
                    ClassField {
                        name: "expansionSetCode".into(),
                        type_code: b'L',
                        signature: Some("Ljava/lang/String;".into()),
                    },
                    ClassField {
                        name: "id".into(),
                        type_code: b'L',
                        signature: Some("Ljava/util/UUID;".into()),
                    },
                    ClassField {
                        name: "playableStats".into(),
                        type_code: b'L',
                        signature: Some("Lmage/players/PlayableObjectStats;".into()),
                    },
                ],
            ))
            .unwrap();
        let card = builder.reserve_node().unwrap();
        builder
            .define_node(
                card,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: simple_card_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Boolean(false)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(true)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(false)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(false)),
                            FieldValue::Reference(Some(card_number)),
                            FieldValue::Reference(Some(set_code)),
                            FieldValue::Reference(Some(card_id)),
                            FieldValue::Reference(None),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let mut hash_map_descriptor = descriptor("java.util.HashMap", &[]);
        hash_map_descriptor.flags = 0x03;
        let hash_map_class = builder.add_class(hash_map_descriptor).unwrap();
        let mut linked_map_descriptor = descriptor("java.util.LinkedHashMap", &[]);
        linked_map_descriptor.flags = 0x02;
        linked_map_descriptor.superclass = Some(hash_map_class);
        let linked_map_class = builder.add_class(linked_map_descriptor).unwrap();
        let mut simple_cards_descriptor = descriptor("mage.view.SimpleCardsView", &[]);
        simple_cards_descriptor.superclass = Some(linked_map_class);
        let simple_cards_class = builder.add_class(simple_cards_descriptor).unwrap();
        let simple_cards = builder.reserve_node().unwrap();
        builder
            .define_node(
                simple_cards,
                ValueNode::Object {
                    class_data: vec![
                        ClassData {
                            class: hash_map_class,
                            fields: vec![],
                            custom_data: vec![
                                CustomData::Block(vec![0, 0, 0, 1]),
                                CustomData::Value(card_id),
                                CustomData::Value(card),
                            ],
                        },
                        ClassData {
                            class: linked_map_class,
                            fields: vec![],
                            custom_data: vec![],
                        },
                        ClassData {
                            class: simple_cards_class,
                            fields: vec![],
                            custom_data: vec![],
                        },
                    ],
                },
            )
            .unwrap();

        let named_map = builder.reserve_node().unwrap();
        builder
            .define_node(
                named_map,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: hash_map_class,
                        fields: vec![],
                        custom_data: vec![
                            CustomData::Block(vec![0, 0, 0, 1]),
                            CustomData::Value(player_name),
                            CustomData::Value(simple_cards),
                        ],
                    }],
                },
            )
            .unwrap();

        let game_class = builder
            .add_class(descriptor(
                "mage.view.GameView",
                &[
                    ClassField {
                        name: "opponentHands".into(),
                        type_code: b'L',
                        signature: Some("Ljava/util/Map;".into()),
                    },
                    ClassField {
                        name: "watchedHands".into(),
                        type_code: b'L',
                        signature: Some("Ljava/util/Map;".into()),
                    },
                ],
            ))
            .unwrap();
        let game = builder.reserve_node().unwrap();
        builder
            .define_node(
                game,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: game_class,
                        fields: vec![
                            FieldValue::Reference(Some(named_map)),
                            FieldValue::Reference(Some(named_map)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let graph = builder.finish().unwrap();
        let snapshot = project_game_snapshot(&graph, game).unwrap();
        let opponent = &snapshot.opponent_hands_typed.as_ref().unwrap().entries[0];
        assert_eq!(opponent.player_name.as_deref(), Some("Opponent"));
        assert_eq!(
            opponent.cards.as_ref().unwrap().entries[0]
                .key_uuid
                .as_deref(),
            Some("12345678-9abc-def0-0fed-cba987654321")
        );
        assert_eq!(
            opponent.cards.as_ref().unwrap().entries[0]
                .card
                .as_ref()
                .unwrap()
                .card_number
                .as_deref(),
            Some("001")
        );
        let watched = &snapshot.watched_hands_typed.as_ref().unwrap().entries[0];
        assert_eq!(watched.player_name.as_deref(), Some("Opponent"));
    }

    #[test]
    fn projects_game_can_play_objects_with_typed_ability_records() {
        let mut builder = GraphBuilder::new();
        let uuid_class = builder
            .add_class(descriptor(
                "java.util.UUID",
                &[
                    ClassField {
                        name: "mostSigBits".into(),
                        type_code: b'J',
                        signature: None,
                    },
                    ClassField {
                        name: "leastSigBits".into(),
                        type_code: b'J',
                        signature: None,
                    },
                ],
            ))
            .unwrap();
        let card_id = builder.reserve_node().unwrap();
        builder
            .define_node(
                card_id,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: uuid_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Long(0x1234_5678_9abc_def0)),
                            FieldValue::Primitive(PrimitiveValue::Long(0x0fed_cba9_8765_4321)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let ability_value = add_string(&mut builder, "Cast");
        let record_class = builder
            .add_class(descriptor(
                "mage.players.PlayableObjectRecord",
                &[
                    ClassField {
                        name: "id".into(),
                        type_code: b'L',
                        signature: Some("Ljava/util/UUID;".into()),
                    },
                    ClassField {
                        name: "value".into(),
                        type_code: b'L',
                        signature: Some("Ljava/lang/String;".into()),
                    },
                ],
            ))
            .unwrap();
        let record = builder.reserve_node().unwrap();
        builder
            .define_node(
                record,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: record_class,
                        fields: vec![
                            FieldValue::Reference(Some(card_id)),
                            FieldValue::Reference(Some(ability_value)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let list_class = builder
            .add_class(descriptor("java.util.ArrayList", &[]))
            .unwrap();
        let cast_abilities = builder.reserve_node().unwrap();
        builder
            .define_node(
                cast_abilities,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: list_class,
                        fields: vec![],
                        custom_data: vec![
                            CustomData::Block(vec![0, 0, 0, 1]),
                            CustomData::Value(record),
                        ],
                    }],
                },
            )
            .unwrap();

        let stats_class = builder
            .add_class(descriptor(
                "mage.players.PlayableObjectStats",
                &[
                    ClassField {
                        name: "basicCastAbilities".into(),
                        type_code: b'L',
                        signature: Some("Ljava/util/List;".into()),
                    },
                    ClassField {
                        name: "basicManaAbilities".into(),
                        type_code: b'L',
                        signature: Some("Ljava/util/List;".into()),
                    },
                    ClassField {
                        name: "basicPlayAbilities".into(),
                        type_code: b'L',
                        signature: Some("Ljava/util/List;".into()),
                    },
                    ClassField {
                        name: "other".into(),
                        type_code: b'L',
                        signature: Some("Ljava/util/List;".into()),
                    },
                ],
            ))
            .unwrap();
        let stats = builder.reserve_node().unwrap();
        builder
            .define_node(
                stats,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: stats_class,
                        fields: vec![
                            FieldValue::Reference(Some(cast_abilities)),
                            FieldValue::Reference(None),
                            FieldValue::Reference(None),
                            FieldValue::Reference(None),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let mut map_descriptor = descriptor("java.util.HashMap", &[]);
        map_descriptor.flags = 0x03;
        let map_class = builder.add_class(map_descriptor).unwrap();
        let map = builder.reserve_node().unwrap();
        builder
            .define_node(
                map,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: map_class,
                        fields: vec![],
                        custom_data: vec![
                            CustomData::Block(vec![0, 0, 0, 1]),
                            CustomData::Value(card_id),
                            CustomData::Value(stats),
                        ],
                    }],
                },
            )
            .unwrap();

        let objects_class = builder
            .add_class(descriptor(
                "mage.players.PlayableObjectsList",
                &[ClassField {
                    name: "objects".into(),
                    type_code: b'L',
                    signature: Some("Ljava/util/Map;".into()),
                }],
            ))
            .unwrap();
        let objects = builder.reserve_node().unwrap();
        builder
            .define_node(
                objects,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: objects_class,
                        fields: vec![FieldValue::Reference(Some(map))],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let game_class = builder
            .add_class(descriptor(
                "mage.view.GameView",
                &[ClassField {
                    name: "canPlayObjects".into(),
                    type_code: b'L',
                    signature: Some("Lmage/players/PlayableObjectsList;".into()),
                }],
            ))
            .unwrap();
        let game = builder.reserve_node().unwrap();
        builder
            .define_node(
                game,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: game_class,
                        fields: vec![FieldValue::Reference(Some(objects))],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let graph = builder.finish().unwrap();
        let snapshot = project_game_snapshot(&graph, game).unwrap();
        assert_eq!(snapshot.can_play_objects, Some(objects));
        let entry = &snapshot.can_play_objects_typed.as_ref().unwrap().entries[0];
        assert_eq!(
            entry.key_uuid.as_deref(),
            Some("12345678-9abc-def0-0fed-cba987654321")
        );
        let abilities = entry
            .stats
            .as_ref()
            .unwrap()
            .basic_cast_abilities
            .as_ref()
            .unwrap();
        assert_eq!(
            abilities[0].as_ref().unwrap().value.as_deref(),
            Some("Cast")
        );
        assert_eq!(
            abilities[0].as_ref().unwrap().id_uuid.as_deref(),
            Some("12345678-9abc-def0-0fed-cba987654321")
        );
    }

    #[test]
    fn projects_player_attachment_uuids_and_designation_names() {
        let mut builder = GraphBuilder::new();
        let uuid_class = builder
            .add_class(descriptor(
                "java.util.UUID",
                &[
                    ClassField {
                        name: "mostSigBits".into(),
                        type_code: b'J',
                        signature: None,
                    },
                    ClassField {
                        name: "leastSigBits".into(),
                        type_code: b'J',
                        signature: None,
                    },
                ],
            ))
            .unwrap();
        let attachment = builder.reserve_node().unwrap();
        builder
            .define_node(
                attachment,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: uuid_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Long(0x1234_5678_9abc_def0)),
                            FieldValue::Primitive(PrimitiveValue::Long(0x0fed_cba9_8765_4321)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let list_class = builder
            .add_class(descriptor("java.util.ArrayList", &[]))
            .unwrap();
        let attachments = builder.reserve_node().unwrap();
        builder
            .define_node(
                attachments,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: list_class,
                        fields: vec![],
                        custom_data: vec![
                            CustomData::Block(vec![0, 0, 0, 1]),
                            CustomData::Value(attachment),
                        ],
                    }],
                },
            )
            .unwrap();

        let designation = add_string(&mut builder, "Monarch");
        let designations = builder.reserve_node().unwrap();
        builder
            .define_node(
                designations,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: list_class,
                        fields: vec![],
                        custom_data: vec![
                            CustomData::Block(vec![0, 0, 0, 1]),
                            CustomData::Value(designation),
                        ],
                    }],
                },
            )
            .unwrap();

        let player_class = builder
            .add_class(descriptor(
                "mage.view.PlayerView",
                &[
                    ClassField {
                        name: "attachments".into(),
                        type_code: b'L',
                        signature: Some("Ljava/util/List;".into()),
                    },
                    ClassField {
                        name: "designationNames".into(),
                        type_code: b'L',
                        signature: Some("Ljava/util/List;".into()),
                    },
                ],
            ))
            .unwrap();
        let player = builder.reserve_node().unwrap();
        builder
            .define_node(
                player,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: player_class,
                        fields: vec![
                            FieldValue::Reference(Some(attachments)),
                            FieldValue::Reference(Some(designations)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let graph = builder.finish().unwrap();
        let view = project_player_view(&graph, player).unwrap();
        assert_eq!(view.attachments, Some(attachments));
        assert_eq!(
            view.attachments_uuids,
            Some(vec![Some(
                "12345678-9abc-def0-0fed-cba987654321".to_owned()
            )])
        );
        assert_eq!(view.designation_names, Some(designations));
        assert_eq!(
            view.designation_names_typed,
            Some(vec![Some("Monarch".to_owned())])
        );
    }

    #[test]
    fn projects_player_battlefield_as_uuid_keyed_permanent_views() {
        let mut builder = GraphBuilder::new();

        let simple_card_class = builder
            .add_class(descriptor(
                "mage.view.SimpleCardView",
                &[ClassField {
                    name: "cardNumber".into(),
                    type_code: b'L',
                    signature: Some("Ljava/lang/String;".into()),
                }],
            ))
            .unwrap();
        let mut card_descriptor = descriptor(
            "mage.view.CardView",
            &[ClassField {
                name: "name".into(),
                type_code: b'L',
                signature: Some("Ljava/lang/String;".into()),
            }],
        );
        card_descriptor.superclass = Some(simple_card_class);
        let card_class = builder.add_class(card_descriptor).unwrap();

        let mut permanent_descriptor = descriptor(
            "mage.view.PermanentView",
            &[
                ClassField {
                    name: "tapped".into(),
                    type_code: b'Z',
                    signature: None,
                },
                ClassField {
                    name: "damage".into(),
                    type_code: b'I',
                    signature: None,
                },
                ClassField {
                    name: "mutateView".into(),
                    type_code: b'L',
                    signature: Some("Lmage/view/MutateView;".into()),
                },
            ],
        );
        permanent_descriptor.superclass = Some(card_class);
        let permanent_class = builder.add_class(permanent_descriptor).unwrap();

        let card_number = add_string(&mut builder, "014");
        let card_name = add_string(&mut builder, "Battlefield Permanent");
        let mutate_view_node = builder.reserve_node().unwrap();
        let permanent_node = builder.reserve_node().unwrap();
        builder
            .define_node(
                permanent_node,
                ValueNode::Object {
                    class_data: vec![
                        ClassData {
                            class: simple_card_class,
                            fields: vec![FieldValue::Reference(Some(card_number))],
                            custom_data: vec![],
                        },
                        ClassData {
                            class: card_class,
                            fields: vec![FieldValue::Reference(Some(card_name))],
                            custom_data: vec![],
                        },
                        ClassData {
                            class: permanent_class,
                            fields: vec![
                                FieldValue::Primitive(PrimitiveValue::Boolean(true)),
                                FieldValue::Primitive(PrimitiveValue::Int(3)),
                                FieldValue::Reference(Some(mutate_view_node)),
                            ],
                            custom_data: vec![],
                        },
                    ],
                },
            )
            .unwrap();

        let uuid_class = builder
            .add_class(descriptor(
                "java.util.UUID",
                &[
                    ClassField {
                        name: "mostSigBits".into(),
                        type_code: b'J',
                        signature: None,
                    },
                    ClassField {
                        name: "leastSigBits".into(),
                        type_code: b'J',
                        signature: None,
                    },
                ],
            ))
            .unwrap();
        let mutate_id = builder.reserve_node().unwrap();
        builder
            .define_node(
                mutate_id,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: uuid_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Long(0x1234_5678_9abc_def0)),
                            FieldValue::Primitive(PrimitiveValue::Long(0x0fed_cba9_8765_4321)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let cards_view_class = builder
            .add_class(descriptor("mage.view.CardsView", &[]))
            .unwrap();
        let mut mutate_view_descriptor = descriptor(
            "mage.view.MutateView",
            &[
                ClassField {
                    name: "id".into(),
                    type_code: b'L',
                    signature: Some("Ljava/util/UUID;".into()),
                },
                ClassField {
                    name: "name".into(),
                    type_code: b'L',
                    signature: Some("Ljava/lang/String;".into()),
                },
            ],
        );
        mutate_view_descriptor.superclass = Some(cards_view_class);
        let mutate_view_class = builder.add_class(mutate_view_descriptor).unwrap();
        let mutate_view_name = add_string(&mut builder, "Mutated creature");
        builder
            .define_node(
                mutate_view_node,
                ValueNode::Object {
                    class_data: vec![
                        ClassData {
                            class: cards_view_class,
                            fields: vec![],
                            custom_data: vec![],
                        },
                        ClassData {
                            class: mutate_view_class,
                            fields: vec![
                                FieldValue::Reference(Some(mutate_id)),
                                FieldValue::Reference(Some(mutate_view_name)),
                            ],
                            custom_data: vec![],
                        },
                    ],
                },
            )
            .unwrap();

        let key = builder.reserve_node().unwrap();
        builder
            .define_node(
                key,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: uuid_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Long(0x1234_5678_9abc_def0)),
                            FieldValue::Primitive(PrimitiveValue::Long(0x0fed_cba9_8765_4321)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let mut hash_map = descriptor("java.util.HashMap", &[]);
        hash_map.flags = 0x03;
        let hash_map_class = builder.add_class(hash_map).unwrap();
        let mut linked_map = descriptor("java.util.LinkedHashMap", &[]);
        linked_map.superclass = Some(hash_map_class);
        let linked_map_class = builder.add_class(linked_map).unwrap();

        let battlefield = builder.reserve_node().unwrap();
        builder
            .define_node(
                battlefield,
                ValueNode::Object {
                    class_data: vec![
                        ClassData {
                            class: hash_map_class,
                            fields: vec![],
                            custom_data: vec![
                                CustomData::Block(vec![0, 0, 0, 1]),
                                CustomData::Value(key),
                                CustomData::Value(permanent_node),
                            ],
                        },
                        ClassData {
                            class: linked_map_class,
                            fields: vec![],
                            custom_data: vec![],
                        },
                    ],
                },
            )
            .unwrap();

        let player_class = builder
            .add_class(descriptor(
                "mage.view.PlayerView",
                &[ClassField {
                    name: "battlefield".into(),
                    type_code: b'L',
                    signature: Some("Ljava/util/Map;".into()),
                }],
            ))
            .unwrap();
        let player_node = builder.reserve_node().unwrap();
        builder
            .define_node(
                player_node,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: player_class,
                        fields: vec![FieldValue::Reference(Some(battlefield))],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let graph = builder.finish().unwrap();
        let player = project_player_view(&graph, player_node).unwrap();
        assert_eq!(player.battlefield, Some(battlefield));
        assert!(player.battlefield_cards.is_none());

        let entries = player.battlefield_permanents.as_ref().unwrap();
        assert_eq!(entries.len(), 1);
        assert_eq!(
            entries[0].key_uuid.as_deref(),
            Some("12345678-9abc-def0-0fed-cba987654321")
        );
        let permanent = entries[0].card.as_ref().unwrap();
        assert_eq!(permanent.class_name.as_deref(), Some("mage.view.PermanentView"));
        assert_eq!(permanent.name.as_deref(), Some("Battlefield Permanent"));
        let permanent_state = permanent.permanent.as_ref().unwrap();
        assert_eq!(permanent_state.tapped, Some(true));
        assert_eq!(permanent_state.damage, Some(3));
        assert_eq!(permanent_state.mutate_view, Some(mutate_view_node));
        let mutate_view = permanent_state.mutate_view_typed.as_ref().unwrap();
        assert_eq!(mutate_view.id, Some(mutate_id));
        assert_eq!(
            mutate_view.id_uuid.as_deref(),
            Some("12345678-9abc-def0-0fed-cba987654321")
        );
        assert_eq!(mutate_view.name.as_deref(), Some("Mutated creature"));
        assert!(graph.node(battlefield).is_some());
    }

    #[test]
    fn projects_player_exile_cards_as_typed_cards_view() {
        let mut builder = GraphBuilder::new();

        let simple_card_class = builder
            .add_class(descriptor(
                "mage.view.SimpleCardView",
                &[ClassField {
                    name: "cardNumber".into(),
                    type_code: b'L',
                    signature: Some("Ljava/lang/String;".into()),
                }],
            ))
            .unwrap();
        let mut card_descriptor = descriptor(
            "mage.view.CardView",
            &[ClassField {
                name: "name".into(),
                type_code: b'L',
                signature: Some("Ljava/lang/String;".into()),
            }],
        );
        card_descriptor.superclass = Some(simple_card_class);
        let card_class = builder.add_class(card_descriptor).unwrap();

        let card_number = add_string(&mut builder, "007");
        let card_name = add_string(&mut builder, "Exiled Dragon");
        let card_node = builder.reserve_node().unwrap();
        builder
            .define_node(
                card_node,
                ValueNode::Object {
                    class_data: vec![
                        ClassData {
                            class: simple_card_class,
                            fields: vec![FieldValue::Reference(Some(card_number))],
                            custom_data: vec![],
                        },
                        ClassData {
                            class: card_class,
                            fields: vec![FieldValue::Reference(Some(card_name))],
                            custom_data: vec![],
                        },
                    ],
                },
            )
            .unwrap();

        let uuid_class = builder
            .add_class(descriptor(
                "java.util.UUID",
                &[
                    ClassField {
                        name: "mostSigBits".into(),
                        type_code: b'J',
                        signature: None,
                    },
                    ClassField {
                        name: "leastSigBits".into(),
                        type_code: b'J',
                        signature: None,
                    },
                ],
            ))
            .unwrap();
        let key = builder.reserve_node().unwrap();
        builder
            .define_node(
                key,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: uuid_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Long(0x1234_5678_9abc_def0)),
                            FieldValue::Primitive(PrimitiveValue::Long(0x0fed_cba9_8765_4321)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let mut hash_map = descriptor("java.util.HashMap", &[]);
        hash_map.flags = 0x03;
        let hash_map_class = builder.add_class(hash_map).unwrap();
        let mut linked_map = descriptor("java.util.LinkedHashMap", &[]);
        linked_map.superclass = Some(hash_map_class);
        let linked_map_class = builder.add_class(linked_map).unwrap();
        let mut cards_view = descriptor("mage.view.CardsView", &[]);
        cards_view.superclass = Some(linked_map_class);
        let cards_view_class = builder.add_class(cards_view).unwrap();

        let cards_node = builder.reserve_node().unwrap();
        builder
            .define_node(
                cards_node,
                ValueNode::Object {
                    class_data: vec![
                        ClassData {
                            class: hash_map_class,
                            fields: vec![],
                            custom_data: vec![
                                CustomData::Block(vec![0, 0, 0, 1]),
                                CustomData::Value(key),
                                CustomData::Value(card_node),
                            ],
                        },
                        ClassData {
                            class: linked_map_class,
                            fields: vec![],
                            custom_data: vec![],
                        },
                        ClassData {
                            class: cards_view_class,
                            fields: vec![],
                            custom_data: vec![],
                        },
                    ],
                },
            )
            .unwrap();

        let player_class = builder
            .add_class(descriptor(
                "mage.view.PlayerView",
                &[ClassField {
                    name: "exile".into(),
                    type_code: b'L',
                    signature: Some("Lmage/view/CardsView;".into()),
                }],
            ))
            .unwrap();
        let player_node = builder.reserve_node().unwrap();
        builder
            .define_node(
                player_node,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: player_class,
                        fields: vec![FieldValue::Reference(Some(cards_node))],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let graph = builder.finish().unwrap();
        let player = project_player_view(&graph, player_node).unwrap();
        assert_eq!(player.exile, Some(cards_node));

        let exile_cards = player.exile_cards.as_ref().unwrap();
        assert_eq!(exile_cards.entries.len(), 1);
        let entry = &exile_cards.entries[0];
        assert_eq!(
            entry.key_uuid.as_deref(),
            Some("12345678-9abc-def0-0fed-cba987654321")
        );
        assert_eq!(
            entry.card.as_ref().and_then(|card| card.name.as_deref()),
            Some("Exiled Dragon")
        );
        assert!(graph.node(cards_node).is_some());
    }

    #[test]
    fn projects_nested_user_priority_stop_preferences() {
        let mut builder = GraphBuilder::new();
        let skip_class = builder
            .add_class(descriptor(
                "mage.players.net.SkipPrioritySteps",
                &[
                    ClassField {
                        name: "beforeCombat".into(),
                        type_code: b'Z',
                        signature: None,
                    },
                    ClassField {
                        name: "draw".into(),
                        type_code: b'Z',
                        signature: None,
                    },
                    ClassField {
                        name: "endOfCombat".into(),
                        type_code: b'Z',
                        signature: None,
                    },
                    ClassField {
                        name: "endOfTurn".into(),
                        type_code: b'Z',
                        signature: None,
                    },
                    ClassField {
                        name: "main1".into(),
                        type_code: b'Z',
                        signature: None,
                    },
                    ClassField {
                        name: "main2".into(),
                        type_code: b'Z',
                        signature: None,
                    },
                    ClassField {
                        name: "upkeep".into(),
                        type_code: b'Z',
                        signature: None,
                    },
                ],
            ))
            .unwrap();
        let make_steps = |builder: &mut GraphBuilder, values: [bool; 7]| {
            let node = builder.reserve_node().unwrap();
            builder
                .define_node(
                    node,
                    ValueNode::Object {
                        class_data: vec![ClassData {
                            class: skip_class,
                            fields: values
                                .into_iter()
                                .map(|value| FieldValue::Primitive(PrimitiveValue::Boolean(value)))
                                .collect(),
                            custom_data: vec![],
                        }],
                    },
                )
                .unwrap();
            node
        };
        let opponent_steps =
            make_steps(&mut builder, [true, false, true, false, true, false, true]);
        let your_steps = make_steps(&mut builder, [false, true, false, true, false, true, false]);

        let user_skip_class = builder
            .add_class(descriptor(
                "mage.players.net.UserSkipPrioritySteps",
                &[
                    ClassField {
                        name: "stopOnAllEndPhases".into(),
                        type_code: b'Z',
                        signature: None,
                    },
                    ClassField {
                        name: "stopOnAllMainPhases".into(),
                        type_code: b'Z',
                        signature: None,
                    },
                    ClassField {
                        name: "stopOnDeclareAttackers".into(),
                        type_code: b'Z',
                        signature: None,
                    },
                    ClassField {
                        name: "stopOnDeclareBlockersWithAnyPermanents".into(),
                        type_code: b'Z',
                        signature: None,
                    },
                    ClassField {
                        name: "stopOnDeclareBlockersWithZeroPermanents".into(),
                        type_code: b'Z',
                        signature: None,
                    },
                    ClassField {
                        name: "stopOnStackNewObjects".into(),
                        type_code: b'Z',
                        signature: None,
                    },
                    ClassField {
                        name: "opponentTurn".into(),
                        type_code: b'L',
                        signature: Some("Lmage/players/net/SkipPrioritySteps;".into()),
                    },
                    ClassField {
                        name: "yourTurn".into(),
                        type_code: b'L',
                        signature: Some("Lmage/players/net/SkipPrioritySteps;".into()),
                    },
                ],
            ))
            .unwrap();
        let user_skip = builder.reserve_node().unwrap();
        builder
            .define_node(
                user_skip,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: user_skip_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Boolean(true)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(false)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(true)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(false)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(true)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(false)),
                            FieldValue::Reference(Some(opponent_steps)),
                            FieldValue::Reference(Some(your_steps)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let user_data_class = builder
            .add_class(descriptor(
                "mage.players.net.UserData",
                &[
                    ClassField {
                        name: "allowRequestShowHandCards".into(),
                        type_code: b'Z',
                        signature: None,
                    },
                    ClassField {
                        name: "autoOrderTrigger".into(),
                        type_code: b'Z',
                        signature: None,
                    },
                    ClassField {
                        name: "manaPoolAutomatic".into(),
                        type_code: b'Z',
                        signature: None,
                    },
                    ClassField {
                        name: "manaPoolAutomaticRestricted".into(),
                        type_code: b'Z',
                        signature: None,
                    },
                    ClassField {
                        name: "passPriorityActivation".into(),
                        type_code: b'Z',
                        signature: None,
                    },
                    ClassField {
                        name: "passPriorityCast".into(),
                        type_code: b'Z',
                        signature: None,
                    },
                    ClassField {
                        name: "useFirstManaAbility".into(),
                        type_code: b'Z',
                        signature: None,
                    },
                    ClassField {
                        name: "useSameSettingsForReplacementEffects".into(),
                        type_code: b'Z',
                        signature: None,
                    },
                    ClassField {
                        name: "userSkipPrioritySteps".into(),
                        type_code: b'L',
                        signature: Some("Lmage/players/net/UserSkipPrioritySteps;".into()),
                    },
                ],
            ))
            .unwrap();
        let user_data = builder.reserve_node().unwrap();
        builder
            .define_node(
                user_data,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: user_data_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Boolean(true)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(false)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(true)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(false)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(true)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(false)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(true)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(false)),
                            FieldValue::Reference(Some(user_skip)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let graph = builder.finish().unwrap();
        let view = project_user_data(&graph, user_data).unwrap();
        assert_eq!(view.allow_request_show_hand_cards, Some(true));
        assert_eq!(view.auto_order_trigger, Some(false));
        assert_eq!(view.mana_pool_automatic, Some(true));
        assert_eq!(view.mana_pool_automatic_restricted, Some(false));
        assert_eq!(view.pass_priority_activation, Some(true));
        assert_eq!(view.pass_priority_cast, Some(false));
        assert_eq!(view.use_first_mana_ability, Some(true));
        assert_eq!(view.use_same_settings_for_replacement_effects, Some(false));
        assert_eq!(view.user_skip_priority_steps, Some(user_skip));
        let user_skip = view.user_skip_priority_steps_typed.as_ref().unwrap();
        assert_eq!(user_skip.stop_on_all_end_phases, Some(true));
        let opponent = user_skip.opponent_turn.as_ref().unwrap();
        assert_eq!(opponent.before_combat, Some(true));
        assert_eq!(opponent.draw, Some(false));
        assert_eq!(opponent.upkeep, Some(true));
        let your_turn = user_skip.your_turn.as_ref().unwrap();
        assert_eq!(your_turn.draw, Some(true));
        assert_eq!(your_turn.main2, Some(true));
    }


    #[test]
    fn projects_complete_user_data_and_requested_hand_player_uuid_sets() {
        let mut builder = GraphBuilder::new();
        let flag_name = add_string(&mut builder, "CA");
        let match_history = add_string(&mut builder, "Played 10 matches");
        let tourney_history = add_string(&mut builder, "Joined 4 drafts");
        let user_id_str = add_string(&mut builder, "alice");

        let uuid_class = builder
            .add_class(descriptor(
                "java.util.UUID",
                &[
                    ClassField { name: "mostSigBits".into(), type_code: b'J', signature: None },
                    ClassField { name: "leastSigBits".into(), type_code: b'J', signature: None },
                ],
            ))
            .unwrap();
        let player_id = builder.reserve_node().unwrap();
        builder
            .define_node(
                player_id,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: uuid_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Long(0x1111_2222_3333_4444)),
                            FieldValue::Primitive(PrimitiveValue::Long(0x5555_6666_7777_8888)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();
        let requested_id = builder.reserve_node().unwrap();
        builder
            .define_node(
                requested_id,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: uuid_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Long(0xaaaa_bbbb_cccc_dddd_u64 as i64)),
                            FieldValue::Primitive(PrimitiveValue::Long(0xeeee_ffff_0000_1111_u64 as i64)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let mut set_descriptor = descriptor("java.util.HashSet", &[]);
        set_descriptor.flags = 0x03;
        let set_class = builder.add_class(set_descriptor).unwrap();
        let requested_player_ids = builder.reserve_node().unwrap();
        builder
            .define_node(
                requested_player_ids,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: set_class,
                        fields: vec![],
                        custom_data: vec![
                            CustomData::Block(vec![0, 0, 0, 1]),
                            CustomData::Value(requested_id),
                        ],
                    }],
                },
            )
            .unwrap();

        let map_class = builder
            .add_class(descriptor("java.util.HashMap", &[]))
            .unwrap();
        let requested_hand_players = builder.reserve_node().unwrap();
        builder
            .define_node(
                requested_hand_players,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: map_class,
                        fields: vec![],
                        custom_data: vec![
                            CustomData::Block(vec![0, 0, 0, 1]),
                            CustomData::Value(player_id),
                            CustomData::Value(requested_player_ids),
                        ],
                    }],
                },
            )
            .unwrap();

        let user_data_class = builder
            .add_class(descriptor(
                "mage.players.net.UserData",
                &[
                    ClassField { name: "allowRequestShowHandCards".into(), type_code: b'Z', signature: None },
                    ClassField { name: "askMoveToGraveOrder".into(), type_code: b'Z', signature: None },
                    ClassField { name: "autoOrderTrigger".into(), type_code: b'Z', signature: None },
                    ClassField { name: "autoTargetLevel".into(), type_code: b'I', signature: None },
                    ClassField { name: "avatarId".into(), type_code: b'I', signature: None },
                    ClassField { name: "confirmEmptyManaPool".into(), type_code: b'Z', signature: None },
                    ClassField { name: "constructedRating".into(), type_code: b'I', signature: None },
                    ClassField { name: "generalRating".into(), type_code: b'I', signature: None },
                    ClassField { name: "groupId".into(), type_code: b'I', signature: None },
                    ClassField { name: "limitedRating".into(), type_code: b'I', signature: None },
                    ClassField { name: "matchQuitRatio".into(), type_code: b'I', signature: None },
                    ClassField { name: "manaPoolAutomatic".into(), type_code: b'Z', signature: None },
                    ClassField { name: "manaPoolAutomaticRestricted".into(), type_code: b'Z', signature: None },
                    ClassField { name: "passPriorityActivation".into(), type_code: b'Z', signature: None },
                    ClassField { name: "passPriorityCast".into(), type_code: b'Z', signature: None },
                    ClassField { name: "tourneyQuitRatio".into(), type_code: b'I', signature: None },
                    ClassField { name: "useFirstManaAbility".into(), type_code: b'Z', signature: None },
                    ClassField { name: "useSameSettingsForReplacementEffects".into(), type_code: b'Z', signature: None },
                    ClassField { name: "flagName".into(), type_code: b'L', signature: Some("Ljava/lang/String;".into()) },
                    ClassField { name: "matchHistory".into(), type_code: b'L', signature: Some("Ljava/lang/String;".into()) },
                    ClassField { name: "requestedHandPlayersList".into(), type_code: b'L', signature: Some("Ljava/util/Map;".into()) },
                    ClassField { name: "tourneyHistory".into(), type_code: b'L', signature: Some("Ljava/lang/String;".into()) },
                    ClassField { name: "userIdStr".into(), type_code: b'L', signature: Some("Ljava/lang/String;".into()) },
                ],
            ))
            .unwrap();
        let user_data = builder.reserve_node().unwrap();
        builder
            .define_node(
                user_data,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: user_data_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Boolean(true)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(false)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(true)),
                            FieldValue::Primitive(PrimitiveValue::Int(2)),
                            FieldValue::Primitive(PrimitiveValue::Int(17)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(false)),
                            FieldValue::Primitive(PrimitiveValue::Int(1850)),
                            FieldValue::Primitive(PrimitiveValue::Int(1750)),
                            FieldValue::Primitive(PrimitiveValue::Int(2)),
                            FieldValue::Primitive(PrimitiveValue::Int(1650)),
                            FieldValue::Primitive(PrimitiveValue::Int(5)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(true)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(true)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(false)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(true)),
                            FieldValue::Primitive(PrimitiveValue::Int(3)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(true)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(false)),
                            FieldValue::Reference(Some(flag_name)),
                            FieldValue::Reference(Some(match_history)),
                            FieldValue::Reference(Some(requested_hand_players)),
                            FieldValue::Reference(Some(tourney_history)),
                            FieldValue::Reference(Some(user_id_str)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let view = project_user_data(&builder.finish().unwrap(), user_data).unwrap();
        assert_eq!(view.constructed_rating, Some(1850));
        assert_eq!(view.general_rating, Some(1750));
        assert_eq!(view.group_id, Some(2));
        assert_eq!(view.limited_rating, Some(1650));
        assert_eq!(view.match_quit_ratio, Some(5));
        assert_eq!(view.tourney_quit_ratio, Some(3));
        assert_eq!(view.match_history.as_deref(), Some("Played 10 matches"));
        assert_eq!(view.tourney_history.as_deref(), Some("Joined 4 drafts"));
        assert_eq!(view.user_id_str.as_deref(), Some("alice"));
        assert_eq!(view.requested_hand_players, Some(requested_hand_players));
        let entry = &view.requested_hand_players_typed.as_ref().unwrap()[0];
        assert_eq!(entry.player_id_node, Some(player_id));
        assert_eq!(entry.player_id.as_deref(), Some("11112222-3333-4444-5555-666677778888"));
        assert_eq!(entry.requested_player_ids_node, Some(requested_player_ids));
        assert_eq!(
            entry.requested_player_ids.as_deref(),
            Some(&[Some("aaaabbbb-cccc-dddd-eeee-ffff00001111".to_owned())][..])
        );
    }

    #[test]
    fn projects_player_mana_counters_and_non_secret_user_preferences() {
        let mut builder = GraphBuilder::new();
        let flag_name = add_string(&mut builder, "CA");

        let user_data_class = builder
            .add_class(descriptor(
                "mage.players.net.UserData",
                &[
                    ClassField {
                        name: "askMoveToGraveOrder".into(),
                        type_code: b'Z',
                        signature: None,
                    },
                    ClassField {
                        name: "autoTargetLevel".into(),
                        type_code: b'I',
                        signature: None,
                    },
                    ClassField {
                        name: "avatarId".into(),
                        type_code: b'I',
                        signature: None,
                    },
                    ClassField {
                        name: "confirmEmptyManaPool".into(),
                        type_code: b'Z',
                        signature: None,
                    },
                    ClassField {
                        name: "flagName".into(),
                        type_code: b'L',
                        signature: Some("Ljava/lang/String;".into()),
                    },
                ],
            ))
            .unwrap();
        let user_data = builder.reserve_node().unwrap();
        builder
            .define_node(
                user_data,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: user_data_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Boolean(true)),
                            FieldValue::Primitive(PrimitiveValue::Int(2)),
                            FieldValue::Primitive(PrimitiveValue::Int(17)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(false)),
                            FieldValue::Reference(Some(flag_name)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let mana_pool_class = builder
            .add_class(descriptor(
                "mage.view.ManaPoolView",
                &[
                    ClassField {
                        name: "black".into(),
                        type_code: b'I',
                        signature: None,
                    },
                    ClassField {
                        name: "blue".into(),
                        type_code: b'I',
                        signature: None,
                    },
                    ClassField {
                        name: "colorless".into(),
                        type_code: b'I',
                        signature: None,
                    },
                    ClassField {
                        name: "green".into(),
                        type_code: b'I',
                        signature: None,
                    },
                    ClassField {
                        name: "red".into(),
                        type_code: b'I',
                        signature: None,
                    },
                    ClassField {
                        name: "white".into(),
                        type_code: b'I',
                        signature: None,
                    },
                ],
            ))
            .unwrap();
        let mana_pool = builder.reserve_node().unwrap();
        builder
            .define_node(
                mana_pool,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: mana_pool_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Int(1)),
                            FieldValue::Primitive(PrimitiveValue::Int(2)),
                            FieldValue::Primitive(PrimitiveValue::Int(3)),
                            FieldValue::Primitive(PrimitiveValue::Int(4)),
                            FieldValue::Primitive(PrimitiveValue::Int(5)),
                            FieldValue::Primitive(PrimitiveValue::Int(6)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let counter_name = add_string(&mut builder, "Poison");
        let counter_class = builder
            .add_class(descriptor(
                "mage.view.CounterView",
                &[
                    ClassField {
                        name: "count".into(),
                        type_code: b'I',
                        signature: None,
                    },
                    ClassField {
                        name: "name".into(),
                        type_code: b'L',
                        signature: Some("Ljava/lang/String;".into()),
                    },
                ],
            ))
            .unwrap();
        let counter = builder.reserve_node().unwrap();
        builder
            .define_node(
                counter,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: counter_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Int(3)),
                            FieldValue::Reference(Some(counter_name)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();
        let list_class = builder
            .add_class(descriptor("java.util.ArrayList", &[]))
            .unwrap();
        let counters = builder.reserve_node().unwrap();
        builder
            .define_node(
                counters,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: list_class,
                        fields: vec![],
                        custom_data: vec![
                            CustomData::Block(vec![0, 0, 0, 1]),
                            CustomData::Value(counter),
                        ],
                    }],
                },
            )
            .unwrap();

        let player_class = builder
            .add_class(descriptor(
                "mage.view.PlayerView",
                &[
                    ClassField {
                        name: "counters".into(),
                        type_code: b'L',
                        signature: Some("Ljava/util/List;".into()),
                    },
                    ClassField {
                        name: "manaPool".into(),
                        type_code: b'L',
                        signature: Some("Lmage/view/ManaPoolView;".into()),
                    },
                    ClassField {
                        name: "userData".into(),
                        type_code: b'L',
                        signature: Some("Lmage/players/net/UserData;".into()),
                    },
                ],
            ))
            .unwrap();
        let player = builder.reserve_node().unwrap();
        builder
            .define_node(
                player,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: player_class,
                        fields: vec![
                            FieldValue::Reference(Some(counters)),
                            FieldValue::Reference(Some(mana_pool)),
                            FieldValue::Reference(Some(user_data)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let graph = builder.finish().unwrap();
        let view = project_player_view(&graph, player).unwrap();
        assert_eq!(
            view.counters_typed.as_ref().unwrap()[0]
                .as_ref()
                .unwrap()
                .name
                .as_deref(),
            Some("Poison")
        );
        let mana = view.mana_pool_typed.as_ref().unwrap();
        assert_eq!(mana.black, Some(1));
        assert_eq!(mana.white, Some(6));
        let preferences = view.user_data_typed.as_ref().unwrap();
        assert_eq!(preferences.ask_move_to_grave_order, Some(true));
        assert_eq!(preferences.auto_target_level, Some(2));
        assert_eq!(preferences.avatar_id, Some(17));
        assert_eq!(preferences.confirm_empty_mana_pool, Some(false));
        assert_eq!(preferences.flag_name.as_deref(), Some("CA"));
    }

    #[test]
    fn projects_nested_combat_and_revealed_views_from_game_snapshot() {
        let mut builder = GraphBuilder::new();

        let defender_name = add_string(&mut builder, "Alice");
        let revealed_name = add_string(&mut builder, "Known cards");

        let uuid_class = builder
            .add_class(descriptor(
                "java.util.UUID",
                &[
                    ClassField {
                        name: "mostSigBits".into(),
                        type_code: b'J',
                        signature: None,
                    },
                    ClassField {
                        name: "leastSigBits".into(),
                        type_code: b'J',
                        signature: None,
                    },
                ],
            ))
            .unwrap();
        let defender_id = builder.reserve_node().unwrap();
        builder
            .define_node(
                defender_id,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: uuid_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Long(0x1234_5678_9abc_def0)),
                            FieldValue::Primitive(PrimitiveValue::Long(0x0fed_cba9_8765_4321)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let combat_class = builder
            .add_class(descriptor(
                "mage.view.CombatGroupView",
                &[
                    ClassField {
                        name: "isBlocked".into(),
                        type_code: b'Z',
                        signature: None,
                    },
                    ClassField {
                        name: "attackers".into(),
                        type_code: b'L',
                        signature: Some("Lmage/view/CardsView;".into()),
                    },
                    ClassField {
                        name: "blockers".into(),
                        type_code: b'L',
                        signature: Some("Lmage/view/CardsView;".into()),
                    },
                    ClassField {
                        name: "defenderId".into(),
                        type_code: b'L',
                        signature: Some("Ljava/util/UUID;".into()),
                    },
                    ClassField {
                        name: "defenderName".into(),
                        type_code: b'L',
                        signature: Some("Ljava/lang/String;".into()),
                    },
                ],
            ))
            .unwrap();
        let combat_group = builder.reserve_node().unwrap();
        builder
            .define_node(
                combat_group,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: combat_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Boolean(true)),
                            FieldValue::Reference(None),
                            FieldValue::Reference(None),
                            FieldValue::Reference(Some(defender_id)),
                            FieldValue::Reference(Some(defender_name)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let revealed_class = builder
            .add_class(descriptor(
                "mage.view.RevealedView",
                &[
                    ClassField {
                        name: "cards".into(),
                        type_code: b'L',
                        signature: Some("Lmage/view/CardsView;".into()),
                    },
                    ClassField {
                        name: "name".into(),
                        type_code: b'L',
                        signature: Some("Ljava/lang/String;".into()),
                    },
                ],
            ))
            .unwrap();
        let revealed = builder.reserve_node().unwrap();
        builder
            .define_node(
                revealed,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: revealed_class,
                        fields: vec![
                            FieldValue::Reference(None),
                            FieldValue::Reference(Some(revealed_name)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let list_class = builder
            .add_class(descriptor("java.util.ArrayList", &[]))
            .unwrap();
        let combat_list = builder.reserve_node().unwrap();
        builder
            .define_node(
                combat_list,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: list_class,
                        fields: vec![],
                        custom_data: vec![
                            CustomData::Block(vec![0, 0, 0, 1]),
                            CustomData::Value(combat_group),
                        ],
                    }],
                },
            )
            .unwrap();
        let revealed_list = builder.reserve_node().unwrap();
        builder
            .define_node(
                revealed_list,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: list_class,
                        fields: vec![],
                        custom_data: vec![
                            CustomData::Block(vec![0, 0, 0, 1]),
                            CustomData::Value(revealed),
                        ],
                    }],
                },
            )
            .unwrap();

        let game_class = builder
            .add_class(descriptor(
                "mage.view.GameView",
                &[
                    ClassField {
                        name: "combat".into(),
                        type_code: b'L',
                        signature: Some("Ljava/util/List;".into()),
                    },
                    ClassField {
                        name: "revealed".into(),
                        type_code: b'L',
                        signature: Some("Ljava/util/List;".into()),
                    },
                ],
            ))
            .unwrap();
        let game = builder.reserve_node().unwrap();
        builder
            .define_node(
                game,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: game_class,
                        fields: vec![
                            FieldValue::Reference(Some(combat_list)),
                            FieldValue::Reference(Some(revealed_list)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let graph = builder.finish().unwrap();
        let view = project_game_snapshot(&graph, game).unwrap();
        let combat = view.combat_groups.as_ref().unwrap()[0].as_ref().unwrap();
        assert_eq!(combat.is_blocked, Some(true));
        assert_eq!(combat.defender_id, Some(defender_id));
        assert_eq!(
            combat.defender_id_uuid.as_deref(),
            Some("12345678-9abc-def0-0fed-cba987654321")
        );
        assert_eq!(combat.defender_name.as_deref(), Some("Alice"));
        assert_eq!(
            view.revealed_views.as_ref().unwrap()[0]
                .as_ref()
                .unwrap()
                .name
                .as_deref(),
            Some("Known cards")
        );
    }

    #[test]
    fn projects_personal_game_information_with_a_typed_nested_game_snapshot() {
        let mut builder = GraphBuilder::new();
        let game_view_class = builder
            .add_class(descriptor(
                "mage.view.GameView",
                &[ClassField {
                    name: "turn".into(),
                    type_code: b'I',
                    signature: None,
                }],
            ))
            .unwrap();
        let game_view = builder.reserve_node().unwrap();
        builder
            .define_node(
                game_view,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: game_view_class,
                        fields: vec![FieldValue::Primitive(PrimitiveValue::Int(12))],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let message_class = builder
            .add_class(descriptor(
                "mage.view.GameClientMessage",
                &[ClassField {
                    name: "gameView".into(),
                    type_code: b'L',
                    signature: Some("Lmage/view/GameView;".into()),
                }],
            ))
            .unwrap();
        let message = builder.reserve_node().unwrap();
        builder
            .define_node(
                message,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: message_class,
                        fields: vec![FieldValue::Reference(Some(game_view))],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let event = ClientEvent::from_callback(callback(
            builder.finish().unwrap(),
            message,
            "GAME_INFORM_PERSONAL",
        ));
        assert_eq!(
            event.kind(),
            ClientEventKind::Message(MessageEventKind::PersonalGameInformation)
        );
        let TypedCallbackPayload::GameMessage(message) = event.payload() else {
            panic!("personal game information should project as a game message");
        };
        assert_eq!(message.game_view, Some(game_view));
        assert_eq!(
            message.game_view_typed.as_ref().and_then(|view| view.turn),
            Some(12)
        );
        assert_eq!(
            event.callback().envelope.raw_serialized_callback().as_ref(),
            b"callback-wire"
        );
    }

    #[test]
    fn projects_game_message_target_uuid_set_without_discarding_source_node() {
        let mut builder = GraphBuilder::new();
        let uuid_class = builder
            .add_class(descriptor(
                "java.util.UUID",
                &[
                    ClassField {
                        name: "mostSigBits".into(),
                        type_code: b'J',
                        signature: None,
                    },
                    ClassField {
                        name: "leastSigBits".into(),
                        type_code: b'J',
                        signature: None,
                    },
                ],
            ))
            .unwrap();

        let first_uuid = builder.reserve_node().unwrap();
        builder
            .define_node(
                first_uuid,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: uuid_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Long(0x1234_5678_9abc_def0)),
                            FieldValue::Primitive(PrimitiveValue::Long(0x0fed_cba9_8765_4321)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();
        let second_uuid = builder.reserve_node().unwrap();
        builder
            .define_node(
                second_uuid,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: uuid_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Long(0)),
                            FieldValue::Primitive(PrimitiveValue::Long(2)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let mut set_descriptor = descriptor("java.util.HashSet", &[]);
        set_descriptor.flags = 0x03;
        let set_class = builder.add_class(set_descriptor).unwrap();
        let targets = builder.reserve_node().unwrap();
        builder
            .define_node(
                targets,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: set_class,
                        fields: vec![],
                        custom_data: vec![
                            CustomData::Block(vec![0, 0, 0, 2]),
                            CustomData::Value(first_uuid),
                            CustomData::Value(second_uuid),
                        ],
                    }],
                },
            )
            .unwrap();

        let message_class = builder
            .add_class(descriptor(
                "mage.view.GameClientMessage",
                &[ClassField {
                    name: "targets".into(),
                    type_code: b'L',
                    signature: Some("Ljava/util/Set;".into()),
                }],
            ))
            .unwrap();
        let message = builder.reserve_node().unwrap();
        builder
            .define_node(
                message,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: message_class,
                        fields: vec![FieldValue::Reference(Some(targets))],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let graph = builder.finish().unwrap();
        let view = project_game_message(&graph, message).unwrap();
        assert_eq!(view.targets, Some(targets));
        assert_eq!(
            view.target_ids,
            Some(vec![
                Some("12345678-9abc-def0-0fed-cba987654321".to_owned()),
                Some("00000000-0000-0000-0000-000000000002".to_owned()),
            ])
        );
    }

    #[test]
    fn projects_uuid_sets_nested_in_game_prompt_options() {
        let mut builder = GraphBuilder::new();
        let uuid_class = builder
            .add_class(descriptor(
                "java.util.UUID",
                &[
                    ClassField {
                        name: "mostSigBits".into(),
                        type_code: b'J',
                        signature: None,
                    },
                    ClassField {
                        name: "leastSigBits".into(),
                        type_code: b'J',
                        signature: None,
                    },
                ],
            ))
            .unwrap();
        let first_uuid = add_uuid(
            &mut builder,
            uuid_class,
            0x1234_5678_9abc_def0,
            0x0fed_cba9_8765_4321,
        );
        let second_uuid = add_uuid(&mut builder, uuid_class, 0, 2);

        let mut set_descriptor = descriptor("java.util.HashSet", &[]);
        set_descriptor.flags = 0x03;
        let set_class = builder.add_class(set_descriptor).unwrap();
        let possible_targets = builder.reserve_node().unwrap();
        builder
            .define_node(
                possible_targets,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: set_class,
                        fields: vec![],
                        custom_data: vec![
                            CustomData::Block(vec![0, 0, 0, 2]),
                            CustomData::Value(first_uuid),
                            CustomData::Value(second_uuid),
                        ],
                    }],
                },
            )
            .unwrap();

        let key = add_string(&mut builder, "possibleTargets");
        let mut map_descriptor = descriptor("java.util.HashMap", &[]);
        map_descriptor.flags = 0x03;
        let map_class = builder.add_class(map_descriptor).unwrap();
        let options = builder.reserve_node().unwrap();
        builder
            .define_node(
                options,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: map_class,
                        fields: vec![],
                        custom_data: vec![
                            CustomData::Block(vec![0, 0, 0, 1]),
                            CustomData::Value(key),
                            CustomData::Value(possible_targets),
                        ],
                    }],
                },
            )
            .unwrap();

        let message_class = builder
            .add_class(descriptor(
                "mage.view.GameClientMessage",
                &[ClassField {
                    name: "options".into(),
                    type_code: b'L',
                    signature: Some("Ljava/util/Map;".into()),
                }],
            ))
            .unwrap();
        let message = builder.reserve_node().unwrap();
        builder
            .define_node(
                message,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: message_class,
                        fields: vec![FieldValue::Reference(Some(options))],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let graph = builder.finish().unwrap();
        let view = project_game_message(&graph, message).unwrap();
        let entry = view
            .options_entries
            .as_ref()
            .and_then(|entries| entries.first())
            .unwrap();
        assert_eq!(entry.key_text.as_deref(), Some("possibleTargets"));
        assert_eq!(entry.value_node, Some(possible_targets));
        assert_eq!(
            entry.value_uuids,
            Some(vec![
                Some("12345678-9abc-def0-0fed-cba987654321".to_owned()),
                Some("00000000-0000-0000-0000-000000000002".to_owned()),
            ])
        );
    }

    #[test]
    fn game_prompt_projection_preserves_choice_and_arbitrary_option_nodes() {
        let mut builder = GraphBuilder::new();
        let key = add_string(&mut builder, "mode");
        let opaque_class = builder
            .add_class(descriptor("mage.choices.ServerChoice", &[]))
            .unwrap();
        let opaque = builder.reserve_node().unwrap();
        builder
            .define_node(
                opaque,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: opaque_class,
                        fields: vec![],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let header_key = add_string(&mut builder, "header");
        let header_value = add_string(&mut builder, "Distribute mana");
        let cancel_key = add_string(&mut builder, "canCancel");
        let boolean_class = builder
            .add_class(descriptor(
                "java.lang.Boolean",
                &[ClassField {
                    name: "value".into(),
                    type_code: b'Z',
                    signature: None,
                }],
            ))
            .unwrap();
        let can_cancel = builder.reserve_node().unwrap();
        builder
            .define_node(
                can_cancel,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: boolean_class,
                        fields: vec![FieldValue::Primitive(PrimitiveValue::Boolean(true))],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let integer_key = add_string(&mut builder, "amount");
        let integer_class = builder
            .add_class(descriptor(
                "java.lang.Integer",
                &[ClassField {
                    name: "value".into(),
                    type_code: b'I',
                    signature: None,
                }],
            ))
            .unwrap();
        let integer_value = builder.reserve_node().unwrap();
        builder
            .define_node(
                integer_value,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: integer_class,
                        fields: vec![FieldValue::Primitive(PrimitiveValue::Int(7))],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let map_class = builder
            .add_class(descriptor("java.util.HashMap", &[]))
            .unwrap();
        let options = builder.reserve_node().unwrap();
        builder
            .define_node(
                options,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: map_class,
                        fields: vec![],
                        custom_data: vec![
                            CustomData::Block(vec![0, 0, 0, 4]),
                            CustomData::Value(key),
                            CustomData::Value(opaque),
                            CustomData::Value(header_key),
                            CustomData::Value(header_value),
                            CustomData::Value(cancel_key),
                            CustomData::Value(can_cancel),
                            CustomData::Value(integer_key),
                            CustomData::Value(integer_value),
                        ],
                    }],
                },
            )
            .unwrap();
        let choice_class = builder
            .add_class(descriptor("mage.choices.PileChoice", &[]))
            .unwrap();
        let choice = builder.reserve_node().unwrap();
        builder
            .define_node(
                choice,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: choice_class,
                        fields: vec![],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();
        let message_class = builder
            .add_class(descriptor(
                "mage.view.GameClientMessage",
                &[
                    ClassField {
                        name: "choice".into(),
                        type_code: b'L',
                        signature: Some("Lmage/choices/Choice;".into()),
                    },
                    ClassField {
                        name: "options".into(),
                        type_code: b'L',
                        signature: Some("Ljava/util/Map;".into()),
                    },
                ],
            ))
            .unwrap();
        let message = builder.reserve_node().unwrap();
        builder
            .define_node(
                message,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: message_class,
                        fields: vec![
                            FieldValue::Reference(Some(choice)),
                            FieldValue::Reference(Some(options)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let graph = builder.finish().unwrap();
        let view = project_game_message(&graph, message).unwrap();
        assert_eq!(view.choice, Some(choice));
        assert_eq!(
            view.choice_class_name.as_deref(),
            Some("mage.choices.PileChoice")
        );
        let entries = view.options_entries.unwrap();
        assert_eq!(entries.len(), 4);
        assert_eq!(entries[0].key_text.as_deref(), Some("mode"));
        assert_eq!(entries[0].value_node, Some(opaque));
        assert_eq!(
            entries[0].value_class_name.as_deref(),
            Some("mage.choices.ServerChoice")
        );
        assert_eq!(entries[0].value_string, None);
        assert_eq!(entries[0].value_boolean, None);
        assert_eq!(entries[0].value_integer, None);
        assert_eq!(entries[1].key_text.as_deref(), Some("header"));
        assert_eq!(entries[1].value_string.as_deref(), Some("Distribute mana"));
        assert_eq!(entries[2].key_text.as_deref(), Some("canCancel"));
        assert_eq!(entries[2].value_boolean, Some(true));
        assert_eq!(entries[3].key_text.as_deref(), Some("amount"));
        assert_eq!(entries[3].value_integer, Some(7));
    }

    #[test]
    fn projects_pinned_lobby_table_and_seat_fields_from_room_table_list() {
        let mut builder = GraphBuilder::new();

        let uuid_class = builder
            .add_class(descriptor(
                "java.util.UUID",
                &[
                    ClassField {
                        name: "mostSigBits".into(),
                        type_code: b'J',
                        signature: None,
                    },
                    ClassField {
                        name: "leastSigBits".into(),
                        type_code: b'J',
                        signature: None,
                    },
                ],
            ))
            .unwrap();
        let table_id = builder.reserve_node().unwrap();
        builder
            .define_node(
                table_id,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: uuid_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Long(0x1234_5678_9abc_def0)),
                            FieldValue::Primitive(PrimitiveValue::Long(0x0fed_cba9_8765_4321)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();
        let player_id = builder.reserve_node().unwrap();
        builder
            .define_node(
                player_id,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: uuid_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Long(0xaaaa_aaaa_bbbb_cccc_u64 as i64)),
                            FieldValue::Primitive(PrimitiveValue::Long(0xdddd_eeee_ffff_0001_u64 as i64)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let table_name = add_string(&mut builder, "Friday Commander");
        let table_state = add_string(&mut builder, "WAITING");
        let table_state_text = add_string(&mut builder, "Waiting for players");
        let game_type = add_string(&mut builder, "Commander");
        let deck_type = add_string(&mut builder, "Commander");
        let controller_name = add_string(&mut builder, "Alice");
        let additional_info_full = add_string(&mut builder, "Bring a casual deck");
        let minimum_rating = add_string(&mut builder, "1600");
        let quit_ratio = add_string(&mut builder, "2%");
        let seats_info = add_string(&mut builder, "1/4");
        let player_name = add_string(&mut builder, "Alice");
        let player_type = add_string(&mut builder, "HUMAN");
        let flag_name = add_string(&mut builder, "CA");
        let history = add_string(&mut builder, "Won 3 of the last 5 matches");

        let seat_class = builder
            .add_class(descriptor(
                "mage.view.SeatView",
                &[
                    ClassField {
                        name: "constructedRating".into(),
                        type_code: b'I',
                        signature: None,
                    },
                    ClassField {
                        name: "generalRating".into(),
                        type_code: b'I',
                        signature: None,
                    },
                    ClassField {
                        name: "limitedRating".into(),
                        type_code: b'I',
                        signature: None,
                    },
                    ClassField {
                        name: "flagName".into(),
                        type_code: b'L',
                        signature: Some("Ljava/lang/String;".into()),
                    },
                    ClassField {
                        name: "playerId".into(),
                        type_code: b'L',
                        signature: Some("Ljava/util/UUID;".into()),
                    },
                    ClassField {
                        name: "playerName".into(),
                        type_code: b'L',
                        signature: Some("Ljava/lang/String;".into()),
                    },
                    ClassField {
                        name: "playerType".into(),
                        type_code: b'L',
                        signature: Some("Lmage/players/PlayerType;".into()),
                    },
                    ClassField {
                        name: "history".into(),
                        type_code: b'L',
                        signature: Some("Ljava/lang/String;".into()),
                    },
                ],
            ))
            .unwrap();
        let seat = builder.reserve_node().unwrap();
        builder
            .define_node(
                seat,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: seat_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Int(1700)),
                            FieldValue::Primitive(PrimitiveValue::Int(1650)),
                            FieldValue::Primitive(PrimitiveValue::Int(1550)),
                            FieldValue::Reference(Some(flag_name)),
                            FieldValue::Reference(Some(player_id)),
                            FieldValue::Reference(Some(player_name)),
                            FieldValue::Reference(Some(player_type)),
                            FieldValue::Reference(Some(history)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let list_class = builder
            .add_class(descriptor("java.util.ArrayList", &[]))
            .unwrap();
        let seats = builder.reserve_node().unwrap();
        builder
            .define_node(
                seats,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: list_class,
                        fields: vec![],
                        custom_data: vec![
                            CustomData::Block(vec![0, 0, 0, 1]),
                            CustomData::Value(seat),
                        ],
                    }],
                },
            )
            .unwrap();

        let create_time_class = builder
            .add_class(descriptor(
                "java.util.Date",
                &[ClassField {
                    name: "fastTime".into(),
                    type_code: b'J',
                    signature: None,
                }],
            ))
            .unwrap();
        let create_time = builder.reserve_node().unwrap();
        builder
            .define_node(
                create_time,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: create_time_class,
                        fields: vec![FieldValue::Primitive(PrimitiveValue::Long(1_767_225_600_000))],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let game_id = builder.reserve_node().unwrap();
        builder
            .define_node(
                game_id,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: uuid_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Long(0x7777_8888_9999_aaaa_u64 as i64)),
                            FieldValue::Primitive(PrimitiveValue::Long(0xbbbb_cccc_dddd_eeee_u64 as i64)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();
        let games = builder.reserve_node().unwrap();
        builder
            .define_node(
                games,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: list_class,
                        fields: vec![],
                        custom_data: vec![
                            CustomData::Block(vec![0, 0, 0, 1]),
                            CustomData::Value(game_id),
                        ],
                    }],
                },
            )
            .unwrap();

        let table_class = builder
            .add_class(descriptor(
                "mage.view.TableView",
                &[
                    ClassField { name: "isTournament".into(), type_code: b'Z', signature: None },
                    ClassField { name: "limited".into(), type_code: b'Z', signature: None },
                    ClassField { name: "passworded".into(), type_code: b'Z', signature: None },
                    ClassField { name: "rated".into(), type_code: b'Z', signature: None },
                    ClassField { name: "spectatorsAllowed".into(), type_code: b'Z', signature: None },
                    ClassField { name: "controllerName".into(), type_code: b'L', signature: Some("Ljava/lang/String;".into()) },
                    ClassField { name: "deckType".into(), type_code: b'L', signature: Some("Ljava/lang/String;".into()) },
                    ClassField { name: "gameType".into(), type_code: b'L', signature: Some("Ljava/lang/String;".into()) },
                    ClassField { name: "seats".into(), type_code: b'L', signature: Some("Ljava/util/List;".into()) },
                    ClassField { name: "seatsInfo".into(), type_code: b'L', signature: Some("Ljava/lang/String;".into()) },
                    ClassField { name: "tableId".into(), type_code: b'L', signature: Some("Ljava/util/UUID;".into()) },
                    ClassField { name: "tableName".into(), type_code: b'L', signature: Some("Ljava/lang/String;".into()) },
                    ClassField { name: "tableState".into(), type_code: b'L', signature: Some("Lmage/constants/TableState;".into()) },
                    ClassField { name: "tableStateText".into(), type_code: b'L', signature: Some("Ljava/lang/String;".into()) },
                    ClassField { name: "additionalInfoFull".into(), type_code: b'L', signature: Some("Ljava/lang/String;".into()) },
                    ClassField { name: "createTime".into(), type_code: b'L', signature: Some("Ljava/util/Date;".into()) },
                    ClassField { name: "games".into(), type_code: b'L', signature: Some("Ljava/util/List;".into()) },
                    ClassField { name: "minimumRating".into(), type_code: b'L', signature: Some("Ljava/lang/String;".into()) },
                    ClassField { name: "quitRatio".into(), type_code: b'L', signature: Some("Ljava/lang/String;".into()) },
                ],
            ))
            .unwrap();
        let table = builder.reserve_node().unwrap();
        builder
            .define_node(
                table,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: table_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Boolean(false)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(false)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(false)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(true)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(true)),
                            FieldValue::Reference(Some(controller_name)),
                            FieldValue::Reference(Some(deck_type)),
                            FieldValue::Reference(Some(game_type)),
                            FieldValue::Reference(Some(seats)),
                            FieldValue::Reference(Some(seats_info)),
                            FieldValue::Reference(Some(table_id)),
                            FieldValue::Reference(Some(table_name)),
                            FieldValue::Reference(Some(table_state)),
                            FieldValue::Reference(Some(table_state_text)),
                            FieldValue::Reference(Some(additional_info_full)),
                            FieldValue::Reference(Some(create_time)),
                            FieldValue::Reference(Some(games)),
                            FieldValue::Reference(Some(minimum_rating)),
                            FieldValue::Reference(Some(quit_ratio)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let tables = builder.reserve_node().unwrap();
        builder
            .define_node(
                tables,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: list_class,
                        fields: vec![],
                        custom_data: vec![
                            CustomData::Block(vec![0, 0, 0, 1]),
                            CustomData::Null,
                            CustomData::Value(table),
                        ],
                    }],
                },
            )
            .unwrap();

        let graph = builder.finish().unwrap();
        let projected = project_lobby_table_list(&graph, tables).unwrap();
        assert_eq!(projected.len(), 1);
        let table = &projected[0];
        assert_eq!(table.table_id.as_deref(), Some("12345678-9abc-def0-0fed-cba987654321"));
        assert_eq!(table.table_id_node, Some(table_id));
        assert_eq!(table.table_name.as_deref(), Some("Friday Commander"));
        assert_eq!(table.table_state.as_deref(), Some("WAITING"));
        assert_eq!(table.table_state_text.as_deref(), Some("Waiting for players"));
        assert_eq!(table.game_type.as_deref(), Some("Commander"));
        assert_eq!(table.controller_name.as_deref(), Some("Alice"));
        assert_eq!(table.additional_info_full.as_deref(), Some("Bring a casual deck"));
        assert_eq!(table.create_time, Some(create_time));
        assert_eq!(table.games, Some(games));
        assert_eq!(
            table.games_uuids.as_deref(),
            Some(&[Some("77778888-9999-aaaa-bbbb-ccccddddeeee".to_owned())][..])
        );
        assert_eq!(table.minimum_rating.as_deref(), Some("1600"));
        assert_eq!(table.quit_ratio.as_deref(), Some("2%"));
        assert_eq!(table.rated, Some(true));
        assert_eq!(table.passworded, Some(false));
        assert_eq!(table.spectators_allowed, Some(true));
        assert_eq!(table.seats.len(), 1);
        let seat = table.seats[0].as_ref().unwrap();
        assert_eq!(seat.player_id.as_deref(), Some("aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001"));
        assert_eq!(seat.player_id_node, Some(player_id));
        assert_eq!(seat.player_name.as_deref(), Some("Alice"));
        assert_eq!(seat.player_type.as_deref(), Some("HUMAN"));
        assert_eq!(seat.general_rating, Some(1650));
        assert_eq!(seat.flag_name.as_deref(), Some("CA"));
        assert_eq!(seat.history.as_deref(), Some("Won 3 of the last 5 matches"));
    }


    #[test]
    fn projects_tournament_result_with_nested_players_rounds_and_games() {
        let mut builder = GraphBuilder::new();
        let tournament_name = add_string(&mut builder, "Friday Draft");
        let tournament_state = add_string(&mut builder, "IN_PROGRESS");
        let tournament_type = add_string(&mut builder, "SWISS");
        let running_info = add_string(&mut builder, "Round 2");
        let player_name = add_string(&mut builder, "Alice");
        let player_flag = add_string(&mut builder, "CA");
        let player_history = add_string(&mut builder, "Won 3 matches");
        let player_results = add_string(&mut builder, "2-0");
        let player_state = add_string(&mut builder, "ACTIVE");
        let game_players = add_string(&mut builder, "Alice vs Bob");
        let game_result = add_string(&mut builder, "Alice won");
        let game_state = add_string(&mut builder, "FINISHED");

        let uuid_class = builder
            .add_class(descriptor(
                "java.util.UUID",
                &[
                    ClassField { name: "mostSigBits".into(), type_code: b'J', signature: None },
                    ClassField { name: "leastSigBits".into(), type_code: b'J', signature: None },
                ],
            ))
            .unwrap();
        let uuid_node = |builder: &mut GraphBuilder, most: i64, least: i64, class| {
            let node = builder.reserve_node().unwrap();
            builder
                .define_node(
                    node,
                    ValueNode::Object {
                        class_data: vec![ClassData {
                            class,
                            fields: vec![
                                FieldValue::Primitive(PrimitiveValue::Long(most)),
                                FieldValue::Primitive(PrimitiveValue::Long(least)),
                            ],
                            custom_data: vec![],
                        }],
                    },
                )
                .unwrap();
            node
        };
        let game_id = uuid_node(&mut builder, 0x1234_5678_9abc_def0, 0x0fed_cba9_8765_4321, uuid_class);
        let match_id = uuid_node(&mut builder, 0x1111_2222_3333_4444, 0x5555_6666_7777_8888, uuid_class);
        let table_id = uuid_node(&mut builder, 0xaaaa_bbbb_cccc_dddd_u64 as i64, 0xeeee_ffff_0000_1111_u64 as i64, uuid_class);

        let player_class = builder
            .add_class(descriptor(
                "mage.view.TournamentPlayerView",
                &[
                    ClassField { name: "points".into(), type_code: b'I', signature: None },
                    ClassField { name: "quit".into(), type_code: b'Z', signature: None },
                    ClassField { name: "flagName".into(), type_code: b'L', signature: Some("Ljava/lang/String;".into()) },
                    ClassField { name: "history".into(), type_code: b'L', signature: Some("Ljava/lang/String;".into()) },
                    ClassField { name: "name".into(), type_code: b'L', signature: Some("Ljava/lang/String;".into()) },
                    ClassField { name: "results".into(), type_code: b'L', signature: Some("Ljava/lang/String;".into()) },
                    ClassField { name: "state".into(), type_code: b'L', signature: Some("Ljava/lang/String;".into()) },
                ],
            ))
            .unwrap();
        let player = builder.reserve_node().unwrap();
        builder
            .define_node(
                player,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: player_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Int(9)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(false)),
                            FieldValue::Reference(Some(player_flag)),
                            FieldValue::Reference(Some(player_history)),
                            FieldValue::Reference(Some(player_name)),
                            FieldValue::Reference(Some(player_results)),
                            FieldValue::Reference(Some(player_state)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let game_class = builder
            .add_class(descriptor(
                "mage.view.TournamentGameView",
                &[
                    ClassField { name: "roundNum".into(), type_code: b'I', signature: None },
                    ClassField { name: "gameId".into(), type_code: b'L', signature: Some("Ljava/util/UUID;".into()) },
                    ClassField { name: "matchId".into(), type_code: b'L', signature: Some("Ljava/util/UUID;".into()) },
                    ClassField { name: "players".into(), type_code: b'L', signature: Some("Ljava/lang/String;".into()) },
                    ClassField { name: "result".into(), type_code: b'L', signature: Some("Ljava/lang/String;".into()) },
                    ClassField { name: "state".into(), type_code: b'L', signature: Some("Ljava/lang/String;".into()) },
                    ClassField { name: "tableId".into(), type_code: b'L', signature: Some("Ljava/util/UUID;".into()) },
                ],
            ))
            .unwrap();
        let game = builder.reserve_node().unwrap();
        builder
            .define_node(
                game,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: game_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Int(2)),
                            FieldValue::Reference(Some(game_id)),
                            FieldValue::Reference(Some(match_id)),
                            FieldValue::Reference(Some(game_players)),
                            FieldValue::Reference(Some(game_result)),
                            FieldValue::Reference(Some(game_state)),
                            FieldValue::Reference(Some(table_id)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let list_class = builder
            .add_class(descriptor("java.util.ArrayList", &[]))
            .unwrap();
        let games = builder.reserve_node().unwrap();
        builder
            .define_node(
                games,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: list_class,
                        fields: vec![],
                        custom_data: vec![CustomData::Block(vec![0, 0, 0, 1]), CustomData::Value(game)],
                    }],
                },
            )
            .unwrap();
        let round_class = builder
            .add_class(descriptor(
                "mage.view.RoundView",
                &[ClassField {
                    name: "games".into(),
                    type_code: b'L',
                    signature: Some("Ljava/util/List;".into()),
                }],
            ))
            .unwrap();
        let round = builder.reserve_node().unwrap();
        builder
            .define_node(
                round,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: round_class,
                        fields: vec![FieldValue::Reference(Some(games))],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let players = builder.reserve_node().unwrap();
        builder
            .define_node(
                players,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: list_class,
                        fields: vec![],
                        custom_data: vec![CustomData::Block(vec![0, 0, 0, 1]), CustomData::Value(player)],
                    }],
                },
            )
            .unwrap();
        let rounds = builder.reserve_node().unwrap();
        builder
            .define_node(
                rounds,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: list_class,
                        fields: vec![],
                        custom_data: vec![CustomData::Block(vec![0, 0, 0, 1]), CustomData::Value(round)],
                    }],
                },
            )
            .unwrap();

        let date_class = builder
            .add_class(descriptor(
                "java.util.Date",
                &[ClassField { name: "fastTime".into(), type_code: b'J', signature: None }],
            ))
            .unwrap();
        let end_time = builder.reserve_node().unwrap();
        builder
            .define_node(
                end_time,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: date_class,
                        fields: vec![FieldValue::Primitive(PrimitiveValue::Long(1_767_225_600_000))],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let tournament_class = builder
            .add_class(descriptor(
                "mage.view.TournamentView",
                &[
                    ClassField { name: "constructionTime".into(), type_code: b'I', signature: None },
                    ClassField { name: "watchingAllowed".into(), type_code: b'Z', signature: None },
                    ClassField { name: "endTime".into(), type_code: b'L', signature: Some("Ljava/util/Date;".into()) },
                    ClassField { name: "players".into(), type_code: b'L', signature: Some("Ljava/util/List;".into()) },
                    ClassField { name: "rounds".into(), type_code: b'L', signature: Some("Ljava/util/List;".into()) },
                    ClassField { name: "runningInfo".into(), type_code: b'L', signature: Some("Ljava/lang/String;".into()) },
                    ClassField { name: "tournamentName".into(), type_code: b'L', signature: Some("Ljava/lang/String;".into()) },
                    ClassField { name: "tournamentState".into(), type_code: b'L', signature: Some("Ljava/lang/String;".into()) },
                    ClassField { name: "tournamentType".into(), type_code: b'L', signature: Some("Ljava/lang/String;".into()) },
                ],
            ))
            .unwrap();
        let tournament = builder.reserve_node().unwrap();
        builder
            .define_node(
                tournament,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: tournament_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Int(60)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(true)),
                            FieldValue::Reference(Some(end_time)),
                            FieldValue::Reference(Some(players)),
                            FieldValue::Reference(Some(rounds)),
                            FieldValue::Reference(Some(running_info)),
                            FieldValue::Reference(Some(tournament_name)),
                            FieldValue::Reference(Some(tournament_state)),
                            FieldValue::Reference(Some(tournament_type)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let graph = builder.finish().unwrap();
        let view = project_tournament_view(&graph, tournament).unwrap();
        assert_eq!(view.construction_time, Some(60));
        assert_eq!(view.watching_allowed, Some(true));
        assert_eq!(view.end_time_node, Some(end_time));
        assert_eq!(view.tournament_name.as_deref(), Some("Friday Draft"));
        assert_eq!(view.tournament_state.as_deref(), Some("IN_PROGRESS"));
        assert_eq!(view.running_info.as_deref(), Some("Round 2"));
        let player = view.players.as_ref().unwrap()[0].as_ref().unwrap();
        assert_eq!(player.name.as_deref(), Some("Alice"));
        assert_eq!(player.points, Some(9));
        assert_eq!(player.results.as_deref(), Some("2-0"));
        let round = view.rounds.as_ref().unwrap()[0].as_ref().unwrap();
        assert_eq!(round.games_node, Some(games));
        let game = round.games.as_ref().unwrap()[0].as_ref().unwrap();
        assert_eq!(game.round_num, Some(2));
        assert_eq!(game.game_id_node, Some(game_id));
        assert_eq!(game.game_id.as_deref(), Some("12345678-9abc-def0-0fed-cba987654321"));
        assert_eq!(game.match_id.as_deref(), Some("11112222-3333-4444-5555-666677778888"));
        assert_eq!(game.table_id.as_deref(), Some("aaaabbbb-cccc-dddd-eeee-ffff00001111"));
        assert_eq!(game.players.as_deref(), Some("Alice vs Bob"));
        assert_eq!(game.result.as_deref(), Some("Alice won"));

        let init = ClientEvent::from_callback(callback(
            graph.clone(),
            tournament,
            "TOURNAMENT_INIT",
        ));
        assert_eq!(
            init.kind(),
            ClientEventKind::TableChange(TableChangeEventKind::TournamentInit)
        );
        let TypedCallbackPayload::TournamentView(init_view) = init.payload() else {
            panic!("TOURNAMENT_INIT should expose its TournamentView payload");
        };
        assert_eq!(init_view.tournament_name.as_deref(), Some("Friday Draft"));

        let update = ClientEvent::from_callback(callback(
            graph.clone(),
            tournament,
            "TOURNAMENT_UPDATE",
        ));
        assert_eq!(
            update.kind(),
            ClientEventKind::Update(UpdateEventKind::Tournament)
        );
        let TypedCallbackPayload::TournamentView(update_view) = update.payload() else {
            panic!("TOURNAMENT_UPDATE should expose its TournamentView payload");
        };
        assert_eq!(update_view.tournament_state.as_deref(), Some("IN_PROGRESS"));

        let completion = add_string_to_graph_for_test("Tournament completed");
        let over = ClientEvent::from_callback(callback(
            completion.0,
            completion.1,
            "TOURNAMENT_OVER",
        ));
        assert_eq!(
            over.kind(),
            ClientEventKind::TableChange(TableChangeEventKind::TournamentOver)
        );
        assert_eq!(
            over.payload(),
            &TypedCallbackPayload::Text("Tournament completed".into())
        );
    }

    #[test]
    fn projects_room_users_result_and_nested_user_summaries() {
        let mut builder = GraphBuilder::new();
        let flag_name = add_string(&mut builder, "CA");
        let info_games = add_string(&mut builder, "2 active games");
        let info_ping = add_string(&mut builder, "42 ms");
        let match_history = add_string(&mut builder, "Played 18 matches");
        let tourney_history = add_string(&mut builder, "Joined 3 drafts");
        let user_name = add_string(&mut builder, "Alice");

        let user_class = builder
            .add_class(descriptor(
                "mage.view.UsersView",
                &[
                    ClassField { name: "constructedRating".into(), type_code: b'I', signature: None },
                    ClassField { name: "generalRating".into(), type_code: b'I', signature: None },
                    ClassField { name: "limitedRating".into(), type_code: b'I', signature: None },
                    ClassField { name: "matchQuitRatio".into(), type_code: b'I', signature: None },
                    ClassField { name: "tourneyQuitRatio".into(), type_code: b'I', signature: None },
                    ClassField { name: "flagName".into(), type_code: b'L', signature: Some("Ljava/lang/String;".into()) },
                    ClassField { name: "infoGames".into(), type_code: b'L', signature: Some("Ljava/lang/String;".into()) },
                    ClassField { name: "infoPing".into(), type_code: b'L', signature: Some("Ljava/lang/String;".into()) },
                    ClassField { name: "matchHistory".into(), type_code: b'L', signature: Some("Ljava/lang/String;".into()) },
                    ClassField { name: "tourneyHistory".into(), type_code: b'L', signature: Some("Ljava/lang/String;".into()) },
                    ClassField { name: "userName".into(), type_code: b'L', signature: Some("Ljava/lang/String;".into()) },
                ],
            ))
            .unwrap();
        let user = builder.reserve_node().unwrap();
        builder
            .define_node(
                user,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: user_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Int(1850)),
                            FieldValue::Primitive(PrimitiveValue::Int(1750)),
                            FieldValue::Primitive(PrimitiveValue::Int(1650)),
                            FieldValue::Primitive(PrimitiveValue::Int(5)),
                            FieldValue::Primitive(PrimitiveValue::Int(3)),
                            FieldValue::Reference(Some(flag_name)),
                            FieldValue::Reference(Some(info_games)),
                            FieldValue::Reference(Some(info_ping)),
                            FieldValue::Reference(Some(match_history)),
                            FieldValue::Reference(Some(tourney_history)),
                            FieldValue::Reference(Some(user_name)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let list_class = builder
            .add_class(descriptor("java.util.ArrayList", &[]))
            .unwrap();
        let users = builder.reserve_node().unwrap();
        builder
            .define_node(
                users,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: list_class,
                        fields: vec![],
                        custom_data: vec![
                            CustomData::Block(vec![0, 0, 0, 1]),
                            CustomData::Value(user),
                        ],
                    }],
                },
            )
            .unwrap();

        let room_users_class = builder
            .add_class(descriptor(
                "mage.view.RoomUsersView",
                &[
                    ClassField { name: "numberActiveGames".into(), type_code: b'I', signature: None },
                    ClassField { name: "numberGameThreads".into(), type_code: b'I', signature: None },
                    ClassField { name: "numberMaxGames".into(), type_code: b'I', signature: None },
                    ClassField { name: "usersView".into(), type_code: b'L', signature: Some("Ljava/util/List;".into()) },
                ],
            ))
            .unwrap();
        let room_users = builder.reserve_node().unwrap();
        builder
            .define_node(
                room_users,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: room_users_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Int(4)),
                            FieldValue::Primitive(PrimitiveValue::Int(8)),
                            FieldValue::Primitive(PrimitiveValue::Int(20)),
                            FieldValue::Reference(Some(users)),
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
                    class_data: vec![ClassData {
                        class: list_class,
                        fields: vec![],
                        custom_data: vec![
                            CustomData::Block(vec![0, 0, 0, 1]),
                            CustomData::Value(room_users),
                        ],
                    }],
                },
            )
            .unwrap();

        let graph = builder.finish().unwrap();
        let result = project_room_users_list(&graph, root).unwrap();
        let room = result[0].as_ref().unwrap();
        assert_eq!(room.number_active_games, Some(4));
        assert_eq!(room.number_game_threads, Some(8));
        assert_eq!(room.number_max_games, Some(20));
        assert_eq!(room.users_view_node, Some(users));
        let user = room.users.as_ref().unwrap()[0].as_ref().unwrap();
        assert_eq!(user.user_name.as_deref(), Some("Alice"));
        assert_eq!(user.constructed_rating, Some(1850));
        assert_eq!(user.general_rating, Some(1750));
        assert_eq!(user.limited_rating, Some(1650));
        assert_eq!(user.match_quit_ratio, Some(5));
        assert_eq!(user.tourney_quit_ratio, Some(3));
        assert_eq!(user.flag_name.as_deref(), Some("CA"));
        assert_eq!(user.info_games.as_deref(), Some("2 active games"));
        assert_eq!(user.info_ping.as_deref(), Some("42 ms"));
        assert_eq!(user.match_history.as_deref(), Some("Played 18 matches"));
        assert_eq!(user.tourney_history.as_deref(), Some("Joined 3 drafts"));
    }

    #[test]
    fn projects_finished_match_list_with_match_and_table_uuid_values() {
        let mut builder = GraphBuilder::new();
        let match_name = add_string(&mut builder, "Friday match");
        let players = add_string(&mut builder, "Alice vs Bob");
        let result = add_string(&mut builder, "Alice won");

        let uuid_class = builder
            .add_class(descriptor(
                "java.util.UUID",
                &[
                    ClassField { name: "mostSigBits".into(), type_code: b'J', signature: None },
                    ClassField { name: "leastSigBits".into(), type_code: b'J', signature: None },
                ],
            ))
            .unwrap();
        let match_id = builder.reserve_node().unwrap();
        builder
            .define_node(
                match_id,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: uuid_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Long(0x1234_5678_9abc_def0)),
                            FieldValue::Primitive(PrimitiveValue::Long(0x0fed_cba9_8765_4321)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();
        let table_id = builder.reserve_node().unwrap();
        builder
            .define_node(
                table_id,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: uuid_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Long(0x1111_2222_3333_4444)),
                            FieldValue::Primitive(PrimitiveValue::Long(0x5555_6666_7777_8888)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let match_class = builder
            .add_class(descriptor(
                "mage.view.MatchView",
                &[
                    ClassField { name: "isTournament".into(), type_code: b'Z', signature: None },
                    ClassField { name: "rated".into(), type_code: b'Z', signature: None },
                    ClassField { name: "matchId".into(), type_code: b'L', signature: Some("Ljava/util/UUID;".into()) },
                    ClassField { name: "matchName".into(), type_code: b'L', signature: Some("Ljava/lang/String;".into()) },
                    ClassField { name: "players".into(), type_code: b'L', signature: Some("Ljava/lang/String;".into()) },
                    ClassField { name: "result".into(), type_code: b'L', signature: Some("Ljava/lang/String;".into()) },
                    ClassField { name: "tableId".into(), type_code: b'L', signature: Some("Ljava/util/UUID;".into()) },
                ],
            ))
            .unwrap();
        let match_view = builder.reserve_node().unwrap();
        builder
            .define_node(
                match_view,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: match_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Boolean(false)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(true)),
                            FieldValue::Reference(Some(match_id)),
                            FieldValue::Reference(Some(match_name)),
                            FieldValue::Reference(Some(players)),
                            FieldValue::Reference(Some(result)),
                            FieldValue::Reference(Some(table_id)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let list_class = builder
            .add_class(descriptor("java.util.ArrayList", &[]))
            .unwrap();
        let list = builder.reserve_node().unwrap();
        builder
            .define_node(
                list,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: list_class,
                        fields: vec![],
                        custom_data: vec![
                            CustomData::Block(vec![0, 0, 0, 1]),
                            CustomData::Value(match_view),
                        ],
                    }],
                },
            )
            .unwrap();

        let graph = builder.finish().unwrap();
        let matches = project_match_view_list(&graph, list).unwrap();
        let view = matches[0].as_ref().unwrap();
        assert_eq!(view.match_id, Some(match_id));
        assert_eq!(view.match_id_uuid.as_deref(), Some("12345678-9abc-def0-0fed-cba987654321"));
        assert_eq!(view.table_id_uuid.as_deref(), Some("11112222-3333-4444-5555-666677778888"));
        assert_eq!(view.match_name.as_deref(), Some("Friday match"));
        assert_eq!(view.players.as_deref(), Some("Alice vs Bob"));
        assert_eq!(view.result.as_deref(), Some("Alice won"));
        assert_eq!(view.rated, Some(true));
    }

    #[test]
    fn projects_game_end_match_and_player_summaries_without_losing_graph_nodes() {
        let mut builder = GraphBuilder::new();
        let player_name = add_string(&mut builder, "Alice");
        let match_name = add_string(&mut builder, "Evening match");
        let match_result = add_string(&mut builder, "Alice won");

        let player_class = builder
            .add_class(descriptor(
                "mage.view.PlayerView",
                &[
                    ClassField { name: "life".into(), type_code: b'I', signature: None },
                    ClassField { name: "name".into(), type_code: b'L', signature: Some("Ljava/lang/String;".into()) },
                ],
            ))
            .unwrap();
        let player = builder.reserve_node().unwrap();
        builder
            .define_node(
                player,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: player_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Int(3)),
                            FieldValue::Reference(Some(player_name)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let list_class = builder
            .add_class(descriptor("java.util.ArrayList", &[]))
            .unwrap();
        let players = builder.reserve_node().unwrap();
        builder
            .define_node(
                players,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: list_class,
                        fields: vec![],
                        custom_data: vec![
                            CustomData::Block(vec![0, 0, 0, 1]),
                            CustomData::Value(player),
                        ],
                    }],
                },
            )
            .unwrap();

        let uuid_class = builder
            .add_class(descriptor(
                "java.util.UUID",
                &[
                    ClassField { name: "mostSigBits".into(), type_code: b'J', signature: None },
                    ClassField { name: "leastSigBits".into(), type_code: b'J', signature: None },
                ],
            ))
            .unwrap();
        let game_uuid = builder.reserve_node().unwrap();
        builder
            .define_node(
                game_uuid,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: uuid_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Long(0x1234_5678_9abc_def0)),
                            FieldValue::Primitive(PrimitiveValue::Long(0x0fed_cba9_8765_4321)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();
        let games = builder.reserve_node().unwrap();
        builder
            .define_node(
                games,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: list_class,
                        fields: vec![],
                        custom_data: vec![
                            CustomData::Block(vec![0, 0, 0, 1]),
                            CustomData::Value(game_uuid),
                        ],
                    }],
                },
            )
            .unwrap();

        let match_class = builder
            .add_class(descriptor(
                "mage.view.MatchView",
                &[
                    ClassField { name: "isTournament".into(), type_code: b'Z', signature: None },
                    ClassField { name: "rated".into(), type_code: b'Z', signature: None },
                    ClassField { name: "replayAvailable".into(), type_code: b'Z', signature: None },
                    ClassField { name: "matchId".into(), type_code: b'L', signature: Some("Ljava/util/UUID;".into()) },
                    ClassField { name: "matchName".into(), type_code: b'L', signature: Some("Ljava/lang/String;".into()) },
                    ClassField { name: "result".into(), type_code: b'L', signature: Some("Ljava/lang/String;".into()) },
                    ClassField { name: "tableId".into(), type_code: b'L', signature: Some("Ljava/util/UUID;".into()) },
                    ClassField { name: "games".into(), type_code: b'L', signature: Some("Ljava/util/List;".into()) },
                ],
            ))
            .unwrap();
        let match_view = builder.reserve_node().unwrap();
        builder
            .define_node(
                match_view,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: match_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Boolean(false)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(true)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(true)),
                            FieldValue::Reference(Some(game_uuid)),
                            FieldValue::Reference(Some(match_name)),
                            FieldValue::Reference(Some(match_result)),
                            FieldValue::Reference(Some(game_uuid)),
                            FieldValue::Reference(Some(games)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let game_end_class = builder
            .add_class(descriptor(
                "mage.view.GameEndView",
                &[
                    ClassField { name: "clientPlayer".into(), type_code: b'L', signature: Some("Lmage/view/PlayerView;".into()) },
                    ClassField { name: "matchView".into(), type_code: b'L', signature: Some("Lmage/view/MatchView;".into()) },
                    ClassField { name: "players".into(), type_code: b'L', signature: Some("Ljava/util/List;".into()) },
                ],
            ))
            .unwrap();
        let game_end = builder.reserve_node().unwrap();
        builder
            .define_node(
                game_end,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: game_end_class,
                        fields: vec![
                            FieldValue::Reference(Some(player)),
                            FieldValue::Reference(Some(match_view)),
                            FieldValue::Reference(Some(players)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let graph = builder.finish().unwrap();
        let view = project_game_end(&graph, game_end).unwrap();
        assert_eq!(view.client_player, Some(player));
        assert_eq!(
            view.client_player_typed.as_ref().and_then(|item| item.name.as_deref()),
            Some("Alice")
        );
        assert_eq!(view.client_player_typed.as_ref().and_then(|item| item.life), Some(3));
        assert_eq!(view.match_view, Some(match_view));
        assert_eq!(
            view.match_view_typed.as_ref().and_then(|item| item.match_name.as_deref()),
            Some("Evening match")
        );
        assert_eq!(
            view.match_view_typed.as_ref().and_then(|item| item.result.as_deref()),
            Some("Alice won")
        );
        assert_eq!(view.match_view_typed.as_ref().and_then(|item| item.rated), Some(true));
        assert_eq!(
            view.match_view_typed.as_ref().and_then(|item| item.match_id_uuid.as_deref()),
            Some("12345678-9abc-def0-0fed-cba987654321")
        );
        assert_eq!(
            view.match_view_typed.as_ref().and_then(|item| item.games_uuids.as_ref()),
            Some(&vec![Some("12345678-9abc-def0-0fed-cba987654321".to_owned())])
        );
        assert_eq!(view.players, Some(players));
        assert_eq!(
            view.players_typed
                .as_ref()
                .and_then(|items| items.first().and_then(Option::as_ref))
                .and_then(|item| item.name.as_deref()),
            Some("Alice")
        );
    }

    #[test]
    fn view_limited_deck_callback_projects_schema_pinned_deck_and_simple_cards() {
        let mut builder = GraphBuilder::new();

        let mut hash_map_descriptor = descriptor("java.util.HashMap", &[]);
        hash_map_descriptor.flags = 0x03;
        let hash_map_class = builder.add_class(hash_map_descriptor).unwrap();
        let mut linked_map_descriptor = descriptor("java.util.LinkedHashMap", &[]);
        linked_map_descriptor.superclass = Some(hash_map_class);
        let linked_map_class = builder.add_class(linked_map_descriptor).unwrap();
        let mut simple_cards_descriptor = descriptor("mage.view.SimpleCardsView", &[]);
        simple_cards_descriptor.superclass = Some(linked_map_class);
        let simple_cards_class = builder.add_class(simple_cards_descriptor).unwrap();

        let empty_simple_cards = |builder: &mut GraphBuilder| {
            let node = builder.reserve_node().unwrap();
            builder
                .define_node(
                    node,
                    ValueNode::Object {
                        class_data: vec![
                            ClassData {
                                class: hash_map_class,
                                fields: vec![],
                                custom_data: vec![CustomData::Block(vec![0, 0, 0, 0])],
                            },
                            ClassData {
                                class: linked_map_class,
                                fields: vec![],
                                custom_data: vec![],
                            },
                            ClassData {
                                class: simple_cards_class,
                                fields: vec![],
                                custom_data: vec![],
                            },
                        ],
                    },
                )
                .unwrap();
            node
        };
        let cards = empty_simple_cards(&mut builder);
        let sideboard = empty_simple_cards(&mut builder);
        let deck_name = add_string(&mut builder, "Limited test deck");
        let deck_class = builder
            .add_class(descriptor(
                "mage.view.DeckView",
                &[
                    ClassField {
                        name: "cards".into(),
                        type_code: b'L',
                        signature: Some("Lmage/view/SimpleCardsView;".into()),
                    },
                    ClassField {
                        name: "name".into(),
                        type_code: b'L',
                        signature: Some("Ljava/lang/String;".into()),
                    },
                    ClassField {
                        name: "sideboard".into(),
                        type_code: b'L',
                        signature: Some("Lmage/view/SimpleCardsView;".into()),
                    },
                ],
            ))
            .unwrap();
        let deck = builder.reserve_node().unwrap();
        builder
            .define_node(
                deck,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: deck_class,
                        fields: vec![
                            FieldValue::Reference(Some(cards)),
                            FieldValue::Reference(Some(deck_name)),
                            FieldValue::Reference(Some(sideboard)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let table_class = builder
            .add_class(descriptor(
                "mage.view.TableClientMessage",
                &[
                    ClassField { name: "flag".into(), type_code: b'Z', signature: None },
                    ClassField { name: "time".into(), type_code: b'I', signature: None },
                    ClassField { name: "currentTableId".into(), type_code: b'L', signature: Some("Ljava/util/UUID;".into()) },
                    ClassField { name: "deck".into(), type_code: b'L', signature: Some("Lmage/view/DeckView;".into()) },
                    ClassField { name: "gameId".into(), type_code: b'L', signature: Some("Ljava/util/UUID;".into()) },
                    ClassField { name: "parentTableId".into(), type_code: b'L', signature: Some("Ljava/util/UUID;".into()) },
                    ClassField { name: "playerId".into(), type_code: b'L', signature: Some("Ljava/util/UUID;".into()) },
                    ClassField { name: "roomId".into(), type_code: b'L', signature: Some("Ljava/util/UUID;".into()) },
                ],
            ))
            .unwrap();
        let table_message = builder.reserve_node().unwrap();
        builder
            .define_node(
                table_message,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: table_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Boolean(false)),
                            FieldValue::Primitive(PrimitiveValue::Int(12)),
                            FieldValue::Reference(None),
                            FieldValue::Reference(Some(deck)),
                            FieldValue::Reference(None),
                            FieldValue::Reference(None),
                            FieldValue::Reference(None),
                            FieldValue::Reference(None),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let graph = builder.finish().unwrap();
        let event = ClientEvent::from_callback(callback(graph, table_message, "VIEW_LIMITED_DECK"));
        let TypedCallbackPayload::TableMessage(message) = event.payload() else {
            panic!("VIEW_LIMITED_DECK must retain its TableClientMessage projection");
        };
        let projected_deck = message.deck_typed.as_ref().expect("typed DeckView");
        assert_eq!(projected_deck.name.as_deref(), Some("Limited test deck"));
        assert_eq!(projected_deck.cards_node, Some(cards));
        assert_eq!(projected_deck.cards.as_ref().map(|view| view.entries.len()), Some(0));
        assert_eq!(projected_deck.sideboard_node, Some(sideboard));
        assert_eq!(projected_deck.sideboard.as_ref().map(|view| view.entries.len()), Some(0));
        assert_eq!(message.deck, Some(deck));
    }

    #[test]
    fn projects_card_sub_types_and_retains_the_source_node() {
        let mut builder = GraphBuilder::new();
        let sub_types_class = builder
            .add_class(descriptor(
                "mage.util.SubTypes",
                &[
                    ClassField {
                        name: "isAllCreatureTypes".into(),
                        type_code: b'Z',
                        signature: None,
                    },
                    ClassField {
                        name: "isAllNonbasicLandTypes".into(),
                        type_code: b'Z',
                        signature: None,
                    },
                ],
            ))
            .unwrap();
        let sub_types = builder.reserve_node().unwrap();
        builder
            .define_node(
                sub_types,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: sub_types_class,
                        fields: vec![
                            FieldValue::Primitive(PrimitiveValue::Boolean(true)),
                            FieldValue::Primitive(PrimitiveValue::Boolean(false)),
                        ],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let card_class = builder
            .add_class(descriptor(
                "mage.view.CardView",
                &[ClassField {
                    name: "subTypes".into(),
                    type_code: b'L',
                    signature: Some("Lmage/util/SubTypes;".into()),
                }],
            ))
            .unwrap();
        let card = builder.reserve_node().unwrap();
        builder
            .define_node(
                card,
                ValueNode::Object {
                    class_data: vec![ClassData {
                        class: card_class,
                        fields: vec![FieldValue::Reference(Some(sub_types))],
                        custom_data: vec![],
                    }],
                },
            )
            .unwrap();

        let graph = builder.finish().unwrap();
        let view = project_card_view(&graph, card).unwrap();
        assert_eq!(view.sub_types, Some(sub_types));
        let typed = view.sub_types_typed.expect("typed SubTypes");
        assert_eq!(typed.is_all_creature_types, Some(true));
        assert_eq!(typed.is_all_nonbasic_land_types, Some(false));
    }

    #[test]
    fn mismatched_known_payload_is_preserved_as_opaque_not_discarded() {
        let mut builder = GraphBuilder::new();
        let node = add_string(&mut builder, "wrong-shape");
        let event =
            ClientEvent::from_callback(callback(builder.finish().unwrap(), node, "CHATMESSAGE"));
        assert!(
            matches!(event.payload(), TypedCallbackPayload::Opaque { node: id, .. } if *id == node)
        );
        assert_eq!(
            event.callback().envelope.raw_serialized_callback().as_ref(),
            b"callback-wire"
        );
    }
}
