//! UI-independent XMage client core.
//!
//! The core owns protocol decoding, session lifecycle and typed application
//! events. SwiftUI must not depend on JBoss, Java serialization or upstream DTO
//! class names.

pub mod callback;
pub mod callback_decode;
pub mod callback_dispatch;
pub mod callback_order;
pub mod callback_transport;
pub mod events;
pub mod runtime;
pub mod session;

pub use callback::CallbackEnvelope;
pub use callback_dispatch::{
    CallbackDispatchDisposition, CallbackDispatchError, CallbackDispatchErrorKind,
    CallbackDispatchLimits, CallbackDispatchResult, CallbackDispatcher, CallbackGapResult,
    CallbackPollError,
};
pub use callback_order::{
    CallbackReorderBuffer, GapDisposition, GapResult, OfferDisposition, OfferError, OfferResult,
    ReorderError, ReorderLimits,
};
pub use callback_transport::{
    CallbackLeaseSchedule, CallbackTransport, CallbackTransportConfig, CallbackTransportError,
    CallbackTransportPoll, LeaseScheduleError,
};
pub use events::{
    AbilityChoiceView, AbilityPickerView, CardMapEntryView, CardViewProjection, ChoiceViewProjection,
    CardsViewProjection, ChatMessageView, ClientEvent, ClientEventKind, ClientLocalEventKind,
    CombatGroupView, CounterView, DeckViewProjection, DraftClientMessageView, DraftPickSuggestView, DraftPickView,
    DraftView, ExileView, GameClientMessageView, GameEndView, GameSnapshotView, LobbySeatSummary,
    LobbyTableSummary, LookedAtView, ManaPoolView, MatchViewProjection, MessageEventKind,
    MultiAmountMessageView, MutateViewProjection, NamedSimpleCardsEntryView, OpaqueMapEntryView,
    NamedSimpleCardsMapProjection, PermanentViewProjection, PlayableObjectMapEntryView,
    PlayableObjectRecordView, PlayableObjectStatsProjection, PlayableObjectsProjection, PlayerView,
    PromptEventKind, RequestedHandPlayersEntryView, RevealedView, RoomUserSummary, RoomUsersSummary, SimpleCardMapEntryView, SimpleCardViewProjection, TournamentGameSummary, TournamentPlayerSummary, TournamentRoundSummary, TournamentViewSummary,
    SimpleCardsViewProjection, SkipPriorityStepsProjection, SubTypesProjection, TableChangeEventKind,
    TableClientMessageView, TypedCallbackPayload, UpdateEventKind, UserDataProjection,
    UserRequestMessageView, UserSkipPriorityStepsProjection, classify_callback,
    project_draft_pick_view, project_lobby_table, project_lobby_table_list, project_match_view_list,
    project_room_users_list, project_tournament_view,
};
pub use runtime::{
    CallbackRecoveryEvent, LeaseRenewalEvent, ManaType, RpcCallHandle, RuntimeRpcFailureClass,
    SessionRuntime, SessionRuntimeConfig, SessionRuntimeError, SessionRuntimeLifecycle,
    SessionRuntimePoll, SessionRuntimeShutdownError, SessionRuntimeShutdownIssue,
    SessionRuntimeStartError, classify_rpc_failure,
};
pub use xmage_java_ser as java_serialization;
pub use xmage_jboss_remoting as jboss_remoting;
pub use xmage_jboss_remoting::{
    MageUserData, SkipPriorityStepsSettings, UserSkipPriorityStepsSettings,
};
pub use xmage_protocol::{CallbackCategory, CallbackMethod, CallbackOrigin};

pub use session::{
    CallbackLease, CallbackTransportRegistration, ClientMageVersion, ConnectedUserSession,
    GameTypeOption, MageServerConnectionConfig, MageServerRpcSession, RpcError, RpcResponse,
    ServerStateView, TournamentTypeOption, UserLoginRequest, UserLoginResult,
    UserSessionStartError, UserSessionStartFailure,
};

pub use callback_decode::{
    CallbackDecodeError, CallbackReceiveError, DecodedClientCallback, decode_callback_invocation,
    receive_callback, try_receive_callback,
};
