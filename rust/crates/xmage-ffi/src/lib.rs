//! Narrow C ABI for the Swift/macOS XMage client.
//!
//! All protocol and session state stays in Rust. Inputs are copied during
//! xmage_session_start. Poll from a background task, not the UI rendering
//! thread: a CREATE_CALLBACK_SOCKET command can perform a bounded connect and
//! Java ObjectStream handshake.

mod result_projection;

use result_projection::{project_graph_node, project_rpc_response};
use std::collections::HashMap;
use std::ffi::{CStr, CString, c_char};
use std::io::ErrorKind;
use std::net::{SocketAddr, TcpListener, ToSocketAddrs, UdpSocket};
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::ptr;
use std::sync::Mutex;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use serde_json::{Value, json};
use xmage_client_core::java_serialization::ObjectGraph;
use xmage_client_core::jboss_remoting::{
    ConnectionError, DeckCardEntry, InvocationBuilder, LimitedOptionsConfig, MatchOptionsConfig,
    RemotingConnection, RpcArgument, TournamentOptionsConfig,
};
use xmage_client_core::{
    AbilityPickerView, CallbackLease, CallbackPollError, CallbackTransportConfig,
    CallbackTransportError, CardViewProjection, ChatMessageView, ClientEvent, ClientEventKind,
    ClientMageVersion, DraftClientMessageView, DraftPickView, GameClientMessageView, GameEndView,
    GameSnapshotView, GameTypeOption, LobbyTableSummary, MageServerConnectionConfig,
    MageServerRpcSession, MageUserData, ManaType, MutateViewProjection, SkipPriorityStepsSettings,
    UserSkipPriorityStepsSettings, MatchViewProjection, MultiAmountMessageView, OpaqueMapEntryView, ChoiceViewProjection,
    PermanentViewProjection, PlayerView, RpcCallHandle, ServerStateView,
    SessionRuntime, SessionRuntimeConfig, SessionRuntimeError, SessionRuntimeLifecycle,
    RoomUserSummary, RoomUsersSummary, TournamentGameSummary, TournamentPlayerSummary,
    TournamentRoundSummary, TournamentViewSummary, TableClientMessageView, TypedCallbackPayload,
    UserLoginRequest, UserRequestMessageView, project_lobby_table, project_lobby_table_list,
    project_match_view_list,
    project_draft_pick_view, project_room_users_list, project_tournament_view,
};

const API_VERSION: u32 = 3;
const START_ERROR_NONE: i32 = 0;
const START_ERROR_RETRYABLE_TRANSPORT: i32 = 1;
const START_ERROR_NON_RETRYABLE: i32 = 2;
const MAX_PENDING_RPC_CALLS: usize = 64;
const MAX_RPC_ARGUMENTS: usize = 16;
const MAX_RPC_SET_ITEMS: usize = 2_048;
const MAX_RPC_ARGUMENT_JSON_BYTES: usize = 512 * 1024;
const MAX_RPC_RESULT_JSON_BYTES: usize = 8 * 1024 * 1024;
const MAX_DECK_CARDS: i32 = 2_000;
const STOCK_NEW_TABLE_MATCH_TIME_LIMIT: &str = "MIN__25";

fn callback_wildcard_bind_host(primary_address: SocketAddr) -> &'static str {
    if primary_address.is_ipv4() {
        "0.0.0.0"
    } else {
        "::"
    }
}

/// C ABI input structure for one session. Required string pointers must refer
/// to NUL-terminated UTF-8 strings and remain valid for xmage_session_start.
/// restore_session_id and user_id_str may be null; user_flag is required.
/// callback_host/port are the locator values advertised by addListener; the secondary address is
/// discovered from the XMage server.
#[repr(C)]
pub struct XmageSessionOptions {
    pub primary_host: *const c_char,
    pub primary_port: u16,
    pub callback_host: *const c_char,
    pub callback_port: u16,
    pub username: *const c_char,
    pub password: *const c_char,
    pub transport_session_id: *const c_char,
    pub player_session_id: *const c_char,
    pub restore_session_id: *const c_char,
    pub lease_session_id: *const c_char,
    pub lease_pinger_id: *const c_char,
    pub listener_id: *const c_char,
    pub user_id_str: *const c_char,
    pub user_flag: *const c_char,
    pub client_major: i32,
    pub client_minor: i32,
    pub client_release: i32,
    pub client_build_time: *const c_char,
    pub client_release_info: *const c_char,
    /// Zero selects 10 seconds.
    pub connect_timeout_ms: u32,
    /// Zero selects 30 seconds.
    pub io_timeout_ms: u32,
    /// Zero selects 2 seconds.
    pub callback_gap_timeout_ms: u32,
}

/// Opaque single-session handle.
pub struct XmageSessionHandle {
    state: Mutex<SessionState>,
}

struct SessionState {
    runtime: SessionRuntime,
    /// A dispatch-rejected callback is returned intact by the Rust core.
    /// Retain that one callback and retry it after the consumer drains events.
    retry_callback: Option<xmage_client_core::DecodedClientCallback>,
    /// Queued prompt responses are completed separately from callback polling.
    pending_rpc_calls: HashMap<u64, RpcCallHandle>,
    /// Method names select optional schema-typed result projections after completion.
    pending_catalog_methods: HashMap<u64, String>,
    /// A lobby query may first need to resolve the user's main room ID.
    pending_table_queries: HashMap<u64, PendingTableQuery>,
    /// Cached for the lifetime of this authenticated session after its first lookup.
    main_room_id: Option<u128>,
    /// Server-provided lobby choice data captured during login.
    lobby_options: ServerLobbyOptions,
    lobby_options_json: String,
    next_rpc_call_id: u64,
}

struct PendingTableQuery {
    stage: PendingTableQueryStage,
}

enum PendingTableQueryStage {
    MainRoomId(RpcCallHandle),
    Tables(RpcCallHandle),
}

/// Owned event returned by xmage_session_next_event. Release with
/// xmage_event_free; all contained pointers remain valid until then.
#[repr(C)]
pub struct XmageOwnedEvent {
    pub message_id: i32,
    pub method_name: *mut c_char,
    pub event_kind: *mut c_char,
    pub object_id: *mut c_char,
    pub payload_json: *mut c_char,
    pub raw_wire_bytes: *mut u8,
    pub raw_wire_length: usize,
}

#[unsafe(no_mangle)]
pub extern "C" fn xmage_ffi_api_version() -> u32 {
    API_VERSION
}

/// Perform primary connection, secondary locator discovery, lease bootstrap,
/// callback-first user login and runtime startup. Returns null on failure.
///
/// # Safety
/// options must point to a readable XmageSessionOptions whose non-null string
/// pointers are valid NUL-terminated UTF-8 strings. error_out must be null or
/// point to writable storage for one char pointer.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xmage_session_start(
    options: *const XmageSessionOptions,
    error_out: *mut *mut c_char,
) -> *mut XmageSessionHandle {
    unsafe { start_session_handle(options, error_out, ptr::null_mut()) }
}

/// Start a session and return a stable failure category for safe app retries.
/// error_code_out is set to 0 on success, 1 for a transient initial transport
/// failure, or 2 for every other failure. Only category 1 should be retried.
///
/// # Safety
/// options must point to a readable XmageSessionOptions whose non-null string
/// pointers are valid NUL-terminated UTF-8 strings. error_out must be null or
/// point to writable storage for one char pointer. error_code_out must point to
/// writable storage for one i32 value.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xmage_session_start_with_error_code(
    options: *const XmageSessionOptions,
    error_out: *mut *mut c_char,
    error_code_out: *mut i32,
) -> *mut XmageSessionHandle {
    if error_code_out.is_null() {
        clear_error(error_out);
        set_error(error_out, "error_code_out must not be null");
        return ptr::null_mut();
    }
    unsafe { start_session_handle(options, error_out, error_code_out) }
}

unsafe fn start_session_handle(
    options: *const XmageSessionOptions,
    error_out: *mut *mut c_char,
    error_code_out: *mut i32,
) -> *mut XmageSessionHandle {
    clear_error(error_out);
    set_start_error_code(error_code_out, START_ERROR_NONE);
    let result = catch_unwind(AssertUnwindSafe(|| unsafe {
        start_session(options, error_code_out)
    }));
    match result {
        Ok(Ok(runtime)) => {
            set_start_error_code(error_code_out, START_ERROR_NONE);
            let lobby_options = ServerLobbyOptions::from(&runtime.login().server_state);
            let lobby_options_json = lobby_options_json(&lobby_options);
            Box::into_raw(Box::new(XmageSessionHandle {
                state: Mutex::new(SessionState {
                    runtime,
                    retry_callback: None,
                    pending_rpc_calls: HashMap::new(),
                    pending_catalog_methods: HashMap::new(),
                    pending_table_queries: HashMap::new(),
                    main_room_id: None,
                    lobby_options,
                    lobby_options_json,
                    next_rpc_call_id: 1,
                }),
            }))
        }
        Ok(Err(error)) => {
            set_error(error_out, error);
            ptr::null_mut()
        }
        Err(_) => {
            set_start_error_code(error_code_out, START_ERROR_NON_RETRYABLE);
            set_error(
                error_out,
                "Rust networking core panicked while starting the session",
            );
            ptr::null_mut()
        }
    }
}

/// Return one typed event: 1 means event_out is populated, 0 means no event is
/// ready, and -1 means error_out contains an allocated error message.
///
/// # Safety
/// handle must be a live handle returned by xmage_session_start and must not be
/// concurrently destroyed. event_out must point to writable event-pointer
/// storage. error_out must be null or point to writable char-pointer storage.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xmage_session_next_event(
    handle: *mut XmageSessionHandle,
    event_out: *mut *mut XmageOwnedEvent,
    error_out: *mut *mut c_char,
) -> i32 {
    clear_error(error_out);
    if event_out.is_null() {
        set_error(error_out, "event_out must not be null");
        return -1;
    }
    unsafe {
        *event_out = ptr::null_mut();
    }

    let result = catch_unwind(AssertUnwindSafe(|| unsafe { next_event(handle) }));
    match result {
        Ok(Ok(Some(event))) => {
            unsafe {
                *event_out = Box::into_raw(Box::new(event));
            }
            1
        }
        Ok(Ok(None)) => 0,
        Ok(Err(error)) => {
            set_error(error_out, error);
            -1
        }
        Err(_) => {
            set_error(
                error_out,
                "Rust networking core panicked while polling the session",
            );
            -1
        }
    }
}

/// Read the stable runtime lifecycle for the authenticated session.
///
/// # Safety
/// handle must be a live session handle. lifecycle_out must point to writable
/// u32 storage, and error_out must be null or point to writable char-pointer
/// storage. The handle must not be destroyed concurrently.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xmage_session_lifecycle(
    handle: *mut XmageSessionHandle,
    lifecycle_out: *mut u32,
    error_out: *mut *mut c_char,
) -> i32 {
    clear_error(error_out);
    if handle.is_null() || lifecycle_out.is_null() {
        set_error(error_out, "handle and lifecycle_out must not be null");
        return -1;
    }

    let result = catch_unwind(AssertUnwindSafe(|| -> Result<u32, String> {
        let handle = unsafe { &*handle };
        let state = handle
            .state
            .lock()
            .map_err(|_| "session handle is poisoned".to_owned())?;
        Ok(session_lifecycle_code(state.runtime.lifecycle()))
    }));

    match result {
        Ok(Ok(code)) => {
            unsafe { *lifecycle_out = code };
            0
        }
        Ok(Err(error)) => {
            set_error(error_out, error);
            -1
        }
        Err(_) => {
            set_error(error_out, "Rust networking core panicked while reading session lifecycle");
            -1
        }
    }
}

/// Queue a prompt RPC and translate its result into the shared C ABI convention.
fn queue_prompt_rpc_ffi(
    call_id_out: *mut u64,
    error_out: *mut *mut c_char,
    panic_message: &'static str,
    enqueue: impl FnOnce() -> Result<u64, String>,
) -> i32 {
    clear_error(error_out);
    if call_id_out.is_null() {
        set_error(error_out, "call_id_out must not be null");
        return -1;
    }
    unsafe { *call_id_out = 0 };

    match catch_unwind(AssertUnwindSafe(enqueue)) {
        Ok(Ok(call_id)) => {
            unsafe { *call_id_out = call_id };
            0
        }
        Ok(Err(error)) => {
            set_error(error_out, error);
            -1
        }
        Err(_) => {
            set_error(error_out, panic_message);
            -1
        }
    }
}

fn prompt_identity(
    game_id: *const c_char,
    player_session_id: *const c_char,
) -> Result<(u128, String), String> {
    let game_id = parse_uuid_string(&required_string(game_id, "game_id")?, "game_id")?;
    let player_session_id = required_string(player_session_id, "player_session_id")?;
    Ok((game_id, player_session_id))
}

/// Queue a Boolean prompt response. Returns 0 when queued and writes call_id_out.
///
/// # Safety
/// handle must be live and not concurrently destroyed. UUID/session string
/// pointers must be valid NUL-terminated UTF-8 strings. call_id_out must be
/// writable; error_out must be null or writable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xmage_session_send_player_boolean(
    handle: *mut XmageSessionHandle,
    game_id: *const c_char,
    player_session_id: *const c_char,
    value: u8,
    call_id_out: *mut u64,
    error_out: *mut *mut c_char,
) -> i32 {
    queue_prompt_rpc_ffi(
        call_id_out,
        error_out,
        "Rust networking core panicked while queuing Boolean response",
        || {
            if value > 1 {
                return Err("Boolean prompt response must be 0 or 1".to_owned());
            }
            let (game_id, player_session_id) = prompt_identity(game_id, player_session_id)?;
            unsafe {
                enqueue_prompt_rpc(handle, |runtime| {
                    runtime.send_player_boolean(game_id, player_session_id, value != 0)
                })
            }
        },
    )
}

/// Queue an Integer prompt response. Poll xmage_session_poll_rpc to observe completion.
///
/// # Safety
/// handle must be live and not concurrently destroyed. UUID/session string
/// pointers must be valid NUL-terminated UTF-8 strings. call_id_out must be
/// writable; error_out must be null or writable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xmage_session_send_player_integer(
    handle: *mut XmageSessionHandle,
    game_id: *const c_char,
    player_session_id: *const c_char,
    value: i32,
    call_id_out: *mut u64,
    error_out: *mut *mut c_char,
) -> i32 {
    queue_prompt_rpc_ffi(
        call_id_out,
        error_out,
        "Rust networking core panicked while queuing Integer response",
        || {
            let (game_id, player_session_id) = prompt_identity(game_id, player_session_id)?;
            unsafe {
                enqueue_prompt_rpc(handle, |runtime| {
                    runtime.send_player_integer(game_id, player_session_id, value)
                })
            }
        },
    )
}

/// Queue a String prompt response. Poll xmage_session_poll_rpc to observe completion.
///
/// # Safety
/// handle must be live and not concurrently destroyed. UUID/session/value string
/// pointers must be valid NUL-terminated UTF-8 strings. call_id_out must be
/// writable; error_out must be null or writable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xmage_session_send_player_string(
    handle: *mut XmageSessionHandle,
    game_id: *const c_char,
    player_session_id: *const c_char,
    value: *const c_char,
    call_id_out: *mut u64,
    error_out: *mut *mut c_char,
) -> i32 {
    queue_prompt_rpc_ffi(
        call_id_out,
        error_out,
        "Rust networking core panicked while queuing String response",
        || {
            let (game_id, player_session_id) = prompt_identity(game_id, player_session_id)?;
            let value = required_string(value, "value")?;
            unsafe {
                enqueue_prompt_rpc(handle, |runtime| {
                    runtime.send_player_string(game_id, player_session_id, value)
                })
            }
        },
    )
}

/// Queue a UUID prompt response. Poll xmage_session_poll_rpc to observe completion.
///
/// # Safety
/// handle must be live and not concurrently destroyed. UUID/session string
/// pointers must be valid NUL-terminated UTF-8 strings. call_id_out must be
/// writable; error_out must be null or writable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xmage_session_send_player_uuid(
    handle: *mut XmageSessionHandle,
    game_id: *const c_char,
    player_session_id: *const c_char,
    value_uuid: *const c_char,
    call_id_out: *mut u64,
    error_out: *mut *mut c_char,
) -> i32 {
    queue_prompt_rpc_ffi(
        call_id_out,
        error_out,
        "Rust networking core panicked while queuing UUID response",
        || {
            let (game_id, player_session_id) = prompt_identity(game_id, player_session_id)?;
            let value_uuid =
                parse_uuid_string(&required_string(value_uuid, "value_uuid")?, "value_uuid")?;
            unsafe {
                enqueue_prompt_rpc(handle, |runtime| {
                    runtime.send_player_uuid(game_id, player_session_id, value_uuid)
                })
            }
        },
    )
}

/// Queue a schema-pinned ManaType prompt response.
///
/// # Safety
/// handle must be live and not concurrently destroyed. UUID/session/type string
/// pointers must be valid NUL-terminated UTF-8 strings. call_id_out must be
/// writable; error_out must be null or writable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xmage_session_send_player_mana_type(
    handle: *mut XmageSessionHandle,
    first_uuid: *const c_char,
    second_uuid: *const c_char,
    player_session_id: *const c_char,
    mana_type: *const c_char,
    call_id_out: *mut u64,
    error_out: *mut *mut c_char,
) -> i32 {
    queue_prompt_rpc_ffi(
        call_id_out,
        error_out,
        "Rust networking core panicked while queuing ManaType response",
        || {
            let first_uuid =
                parse_uuid_string(&required_string(first_uuid, "first_uuid")?, "first_uuid")?;
            let second_uuid =
                parse_uuid_string(&required_string(second_uuid, "second_uuid")?, "second_uuid")?;
            let player_session_id = required_string(player_session_id, "player_session_id")?;
            let mana_type = parse_mana_type(&required_string(mana_type, "mana_type")?)?;
            unsafe {
                enqueue_prompt_rpc(handle, |runtime| {
                    runtime.send_player_mana_type(
                        first_uuid,
                        second_uuid,
                        player_session_id,
                        mana_type,
                    )
                })
            }
        },
    )
}

/// Queue one schema-catalogued MageServer call without a one-off C wrapper
/// for every scalar RPC. The worker validates method and argument types against
/// the pinned XMage catalog before writing the request.
///
/// arguments_json is a bounded JSON array of tagged objects:
/// {"type":"string","value":"..."}, {"type":"boolean","value":true},
/// {"type":"integer","value":1}, {"type":"long","value":1},
/// {"type":"uuid","value":"canonical-or-32-hex-uuid"},
/// {"type":"enum","class":"mage.players.PlayerType","value":"HUMAN"},
/// or {"type":"null"}.
///
/// Complex DTO parameters remain on explicit typed builders. Poll call_id_out
/// via xmage_session_poll_catalog_rpc.
///
/// # Safety
/// handle, method, and arguments_json must be valid for the duration of this
/// call. String pointers must be NUL-terminated UTF-8. Output pointers must be
/// writable; error_out may be null.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xmage_session_call_json(
    handle: *mut XmageSessionHandle,
    method: *const c_char,
    arguments_json: *const c_char,
    call_id_out: *mut u64,
    error_out: *mut *mut c_char,
) -> i32 {
    queue_prompt_rpc_ffi(
        call_id_out,
        error_out,
        "Rust networking core panicked while queuing catalog RPC",
        || {
            let method = required_string_bounded(method, "method", 128)?;
            if method.is_empty() {
                return Err("method must not be empty".to_owned());
            }
            let arguments_json = required_string_bounded(
                arguments_json,
                "arguments_json",
                MAX_RPC_ARGUMENT_JSON_BYTES,
            )?;
            let arguments = parse_rpc_arguments_json(&arguments_json)?;
            unsafe { enqueue_catalog_rpc(handle, &method, arguments) }
        },
    )
}

/// Return the game/deck/player choices supplied by the authenticated XMage
/// ServerState. json_out receives an allocated UTF-8 JSON object; release it
/// with xmage_string_free.
///
/// # Safety
/// handle must be live and not concurrently destroyed. json_out must be writable;
/// error_out must be null or point to writable char-pointer storage.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xmage_session_get_lobby_options(
    handle: *mut XmageSessionHandle,
    json_out: *mut *mut c_char,
    error_out: *mut *mut c_char,
) -> i32 {
    clear_error(error_out);
    if handle.is_null() {
        set_error(error_out, "session handle must not be null");
        return -1;
    }
    if json_out.is_null() {
        set_error(error_out, "json_out must not be null");
        return -1;
    }
    unsafe { *json_out = ptr::null_mut() };
    let result = catch_unwind(AssertUnwindSafe(|| unsafe {
        let handle = &*handle;
        let state = handle
            .state
            .lock()
            .map_err(|_| "session handle is poisoned".to_owned())?;
        CString::new(state.lobby_options_json.clone())
            .map_err(|_| "server lobby options unexpectedly contained a NUL byte".to_owned())
    }));
    match result {
        Ok(Ok(value)) => {
            unsafe { *json_out = value.into_raw() };
            0
        }
        Ok(Err(error)) => {
            set_error(error_out, error);
            -1
        }
        Err(_) => {
            set_error(error_out, "Rust networking core panicked while reading lobby options");
            -1
        }
    }
}

/// Queue a read-only query for the user's main-room tables. The query
/// asynchronously resolves serverGetMainRoomId before roomGetAllTables.
///
/// Returns 0 and writes call_id_out when queued, or -1 on error.
///
/// # Safety
/// handle must be live and not concurrently destroyed. call_id_out must be
/// writable; error_out must be null or point to writable char-pointer storage.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xmage_session_queue_table_list(
    handle: *mut XmageSessionHandle,
    call_id_out: *mut u64,
    error_out: *mut *mut c_char,
) -> i32 {
    queue_prompt_rpc_ffi(
        call_id_out,
        error_out,
        "Rust networking core panicked while queuing the lobby table list",
        || unsafe { enqueue_table_list_rpc(handle) },
    )
}

/// Queue MageServer.roomCreateTable with a validated MatchOptions object.
/// Poll the returned call ID with xmage_session_poll_rpc.
///
/// # Safety
/// handle must be live and not concurrently destroyed. All non-null string
/// pointers must be valid NUL-terminated UTF-8 strings. call_id_out must be writable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xmage_session_create_table(
    handle: *mut XmageSessionHandle,
    player_session_id: *const c_char,
    table_name: *const c_char,
    game_type: *const c_char,
    deck_type: *const c_char,
    password: *const c_char,
    call_id_out: *mut u64,
    error_out: *mut *mut c_char,
) -> i32 {
    queue_prompt_rpc_ffi(
        call_id_out,
        error_out,
        "Rust networking core panicked while queuing roomCreateTable",
        || unsafe {
            enqueue_create_table_rpc(
                handle,
                player_session_id,
                table_name,
                game_type,
                deck_type,
                password,
            )
        },
    )
}

/// Queue MageServer.roomJoinTable with the current human player, exact
/// selected deck printings, and the table password.
///
/// # Safety
/// handle must be live and not concurrently destroyed. All string pointers
/// must be valid NUL-terminated UTF-8 strings. call_id_out must be writable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xmage_session_join_table(
    handle: *mut XmageSessionHandle,
    player_session_id: *const c_char,
    table_id: *const c_char,
    player_name: *const c_char,
    deck_json: *const c_char,
    password: *const c_char,
    call_id_out: *mut u64,
    error_out: *mut *mut c_char,
) -> i32 {
    queue_prompt_rpc_ffi(
        call_id_out,
        error_out,
        "Rust networking core panicked while queuing roomJoinTable",
        || unsafe {
            enqueue_join_table_rpc(
                handle,
                player_session_id,
                table_id,
                player_name,
                deck_json,
                password,
            )
        },
    )
}

/// Queue MageServer.matchStart for the owner after all required seats are occupied.
/// This is the stock client's explicit start action; roomJoinTable does not start a match.
///
/// # Safety
/// handle must be live and not concurrently destroyed. Both string pointers
/// must refer to NUL-terminated UTF-8 strings. call_id_out must be writable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xmage_session_start_match(
    handle: *mut XmageSessionHandle,
    player_session_id: *const c_char,
    table_id: *const c_char,
    call_id_out: *mut u64,
    error_out: *mut *mut c_char,
) -> i32 {
    queue_prompt_rpc_ffi(
        call_id_out,
        error_out,
        "Rust networking core panicked while queuing matchStart",
        || unsafe { enqueue_start_match_rpc(handle, player_session_id, table_id) },
    )
}

/// Queue MageServer.matchQuit for an authenticated player in a running game.
/// This is the stock post-start quit operation; roomLeaveTableOrTournament is
/// rejected once a table has left WAITING/READY_TO_START.
///
/// # Safety
/// handle must be live and not concurrently destroyed. Both string pointers
/// must refer to NUL-terminated UTF-8 strings. call_id_out must be writable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xmage_session_match_quit(
    handle: *mut XmageSessionHandle,
    game_id: *const c_char,
    player_session_id: *const c_char,
    call_id_out: *mut u64,
    error_out: *mut *mut c_char,
) -> i32 {
    queue_prompt_rpc_ffi(
        call_id_out,
        error_out,
        "Rust networking core panicked while queuing matchQuit",
        || unsafe { enqueue_match_quit_rpc(handle, game_id, player_session_id) },
    )
}

/// Queue the stock PlayerActions.leaveTable operation after a successful
/// owner join. This calls roomLeaveTableOrTournament; tableRemove is reserved
/// for rolling back a newly created table whose owner never joined.
///
/// # Safety
/// handle must be live and not concurrently destroyed. Both string pointers
/// must refer to NUL-terminated UTF-8 strings. call_id_out must be writable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xmage_session_leave_table(
    handle: *mut XmageSessionHandle,
    player_session_id: *const c_char,
    table_id: *const c_char,
    call_id_out: *mut u64,
    error_out: *mut *mut c_char,
) -> i32 {
    queue_prompt_rpc_ffi(
        call_id_out,
        error_out,
        "Rust networking core panicked while queuing roomLeaveTableOrTournament",
        || unsafe { enqueue_leave_table_rpc(handle, player_session_id, table_id) },
    )
}

/// Queue MageServer.tableRemove to roll back a newly created table when
/// the owner's subsequent join fails. Uses the cached main-room UUID.
/// Poll the returned call ID with xmage_session_poll_rpc.
///
/// # Safety
/// handle must be live and not concurrently destroyed. Both string pointers
/// must refer to NUL-terminated UTF-8 strings. call_id_out must be writable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xmage_session_remove_table(
    handle: *mut XmageSessionHandle,
    player_session_id: *const c_char,
    table_id: *const c_char,
    call_id_out: *mut u64,
    error_out: *mut *mut c_char,
) -> i32 {
    queue_prompt_rpc_ffi(
        call_id_out,
        error_out,
        "Rust networking core panicked while queuing tableRemove",
        || unsafe { enqueue_remove_table_rpc(handle, player_session_id, table_id) },
    )
}

/// Queue MageServer.roomWatchTable using the cached main-room UUID.
/// Poll the returned call ID with xmage_session_poll_rpc.
///
/// # Safety
/// handle must be live and not concurrently destroyed. String pointers must be
/// valid NUL-terminated UTF-8 strings. call_id_out must be writable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xmage_session_watch_table(
    handle: *mut XmageSessionHandle,
    player_session_id: *const c_char,
    table_id: *const c_char,
    call_id_out: *mut u64,
    error_out: *mut *mut c_char,
) -> i32 {
    queue_prompt_rpc_ffi(
        call_id_out,
        error_out,
        "Rust networking core panicked while queuing roomWatchTable",
        || unsafe { enqueue_watch_table_rpc(handle, player_session_id, table_id) },
    )
}

/// Poll a queued RPC. Returns 0 while pending, 1 on success, or -1 on failure.
///
/// # Safety
/// handle must be live and not concurrently destroyed. error_out must be null
/// or point to writable char-pointer storage.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xmage_session_poll_rpc(
    handle: *mut XmageSessionHandle,
    call_id: u64,
    error_out: *mut *mut c_char,
) -> i32 {
    clear_error(error_out);
    let result = catch_unwind(AssertUnwindSafe(|| unsafe {
        poll_prompt_rpc(handle, call_id)
    }));
    match result {
        Ok(Ok(None)) => 0,
        Ok(Ok(Some(()))) => 1,
        Ok(Err(error)) => {
            set_error(error_out, error);
            -1
        }
        Err(_) => {
            set_error(
                error_out,
                "Rust networking core panicked while polling RPC response",
            );
            -1
        }
    }
}

/// Poll a schema-catalogued generic RPC. Unlike prompt-response polling,
/// a Boolean false result is a valid result value, not a transport rejection.
/// This completion-only API does not yet expose arbitrary result graphs.
///
/// Returns 0 while pending, 1 when the response completed, or -1 on error.
///
/// # Safety
/// handle must be live and not concurrently destroyed. error_out must be null
/// or point to writable char-pointer storage.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xmage_session_poll_catalog_rpc(
    handle: *mut XmageSessionHandle,
    call_id: u64,
    error_out: *mut *mut c_char,
) -> i32 {
    clear_error(error_out);
    let result = catch_unwind(AssertUnwindSafe(|| unsafe {
        poll_catalog_rpc(handle, call_id)
    }));
    match result {
        Ok(Ok(None)) => 0,
        Ok(Ok(Some(()))) => 1,
        Ok(Err(error)) => {
            set_error(error_out, error);
            -1
        }
        Err(_) => {
            set_error(error_out, "Rust networking core panicked while polling catalog RPC");
            -1
        }
    }
}

/// Poll a schema-catalogued RPC and return a bounded JSON projection of
/// its Java result graph. The returned string is allocated by Rust and must
/// be released with xmage_string_free. Boolean false is preserved as a value.
///
/// Returns 0 while pending, 1 when json_out is populated, or -1 on error.
///
/// # Safety
/// handle must be live and not concurrently destroyed. json_out must be
/// writable; error_out may be null or point to writable char-pointer storage.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xmage_session_poll_catalog_rpc_json(
    handle: *mut XmageSessionHandle,
    call_id: u64,
    json_out: *mut *mut c_char,
    error_out: *mut *mut c_char,
) -> i32 {
    clear_error(error_out);
    if json_out.is_null() {
        set_error(error_out, "json_out must not be null");
        return -1;
    }
    unsafe { *json_out = ptr::null_mut() };
    let result = catch_unwind(AssertUnwindSafe(|| unsafe {
        poll_catalog_rpc_json(handle, call_id)
    }));
    match result {
        Ok(Ok(None)) => 0,
        Ok(Ok(Some(value))) => match CString::new(value) {
            Ok(value) => {
                unsafe { *json_out = value.into_raw() };
                1
            }
            Err(_) => {
                set_error(error_out, "RPC result JSON unexpectedly contained a NUL byte");
                -1
            }
        },
        Ok(Err(error)) => {
            set_error(error_out, error);
            -1
        }
        Err(_) => {
            set_error(error_out, "Rust networking core panicked while projecting catalog RPC result");
            -1
        }
    }
}

/// Poll a queued roomCreateTable request. Returns 0 while pending, 1 when
/// table_id_out contains an allocated UUID string, or -1 on error.
/// Release table_id_out with xmage_string_free.
///
/// # Safety
/// handle must be live and not concurrently destroyed. table_id_out must be writable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xmage_session_poll_created_table(
    handle: *mut XmageSessionHandle,
    call_id: u64,
    table_id_out: *mut *mut c_char,
    error_out: *mut *mut c_char,
) -> i32 {
    clear_error(error_out);
    if table_id_out.is_null() {
        set_error(error_out, "table_id_out must not be null");
        return -1;
    }
    unsafe { *table_id_out = ptr::null_mut() };
    let result = catch_unwind(AssertUnwindSafe(|| unsafe {
        poll_created_table_rpc(handle, call_id)
    }));
    match result {
        Ok(Ok(None)) => 0,
        Ok(Ok(Some(table_id))) => match CString::new(table_id) {
            Ok(value) => {
                unsafe { *table_id_out = value.into_raw() };
                1
            }
            Err(_) => {
                set_error(error_out, "XMage table UUID unexpectedly contained a NUL byte");
                -1
            }
        },
        Ok(Err(error)) => {
            set_error(error_out, error);
            -1
        }
        Err(_) => {
            set_error(error_out, "Rust networking core panicked while polling roomCreateTable");
            -1
        }
    }
}

/// Poll an asynchronous room table-list query. Returns 0 while pending,
/// 1 when json_out contains an allocated UTF-8 JSON array, or -1 on error.
/// Release the returned JSON with xmage_string_free.
///
/// # Safety
/// handle must be live and not concurrently destroyed. json_out must be writable;
/// error_out must be null or point to writable char-pointer storage.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xmage_session_poll_table_list(
    handle: *mut XmageSessionHandle,
    call_id: u64,
    json_out: *mut *mut c_char,
    error_out: *mut *mut c_char,
) -> i32 {
    clear_error(error_out);
    if json_out.is_null() {
        set_error(error_out, "json_out must not be null");
        return -1;
    }
    unsafe { *json_out = ptr::null_mut() };

    let result = catch_unwind(AssertUnwindSafe(|| unsafe {
        poll_table_list_rpc(handle, call_id)
    }));
    match result {
        Ok(Ok(None)) => 0,
        Ok(Ok(Some(json))) => match CString::new(json) {
            Ok(value) => {
                unsafe { *json_out = value.into_raw() };
                1
            }
            Err(_) => {
                set_error(error_out, "XMage table list JSON unexpectedly contained a NUL byte");
                -1
            }
        },
        Ok(Err(error)) => {
            set_error(error_out, error);
            -1
        }
        Err(_) => {
            set_error(error_out, "Rust networking core panicked while polling the lobby table list");
            -1
        }
    }
}

/// Remove a queued RPC result after caller cancellation. This does not replay
/// or cancel bytes already sent to XMage; it only releases local pending state.
///
/// # Safety
/// handle must be live and not concurrently destroyed. error_out must be null
/// or point to writable char-pointer storage.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xmage_session_cancel_rpc(
    handle: *mut XmageSessionHandle,
    call_id: u64,
    error_out: *mut *mut c_char,
) -> i32 {
    clear_error(error_out);
    if handle.is_null() {
        set_error(error_out, "session handle must not be null");
        return -1;
    }
    let result = catch_unwind(AssertUnwindSafe(|| unsafe {
        let handle = &*handle;
        let mut state = handle
            .state
            .lock()
            .map_err(|_| "session handle is poisoned".to_owned())?;
        let prompt_removed = state.pending_rpc_calls.remove(&call_id).is_some();
        if prompt_removed {
            state.pending_catalog_methods.remove(&call_id);
        }
        let table_query_removed = state.pending_table_queries.remove(&call_id).is_some();
        if prompt_removed || table_query_removed {
            Ok(())
        } else {
            Err(format!("unknown or already completed RPC call {call_id}"))
        }
    }));
    match result {
        Ok(Ok(())) => 0,
        Ok(Err(error)) => {
            set_error(error_out, error);
            -1
        }
        Err(_) => {
            set_error(
                error_out,
                "Rust networking core panicked while cancelling RPC response",
            );
            -1
        }
    }
}

/// Consume the handle and attempt orderly server-side and local cleanup.
/// Returns 0 on success and -1 if one or more cleanup stages fail.
fn shutdown_session_handle(
    handle: *mut XmageSessionHandle,
    error_out: *mut *mut c_char,
    keep_games_active: bool,
) -> i32 {
    clear_error(error_out);
    if handle.is_null() {
        set_error(error_out, "session handle must not be null");
        return -1;
    }

    let result = catch_unwind(AssertUnwindSafe(|| unsafe {
        let handle = Box::from_raw(handle);
        let state = match handle.state.into_inner() {
            Ok(state) => state,
            Err(poisoned) => poisoned.into_inner(),
        };
        if keep_games_active {
            state.runtime.shutdown_keep_games_active()
        } else {
            state.runtime.shutdown()
        }
    }));

    match result {
        Ok(Ok(())) => 0,
        Ok(Err(error)) => {
            set_error(error_out, error.to_string());
            -1
        }
        Err(_) => {
            set_error(
                error_out,
                "Rust networking core panicked during session shutdown",
            );
            -1
        }
    }
}

/// Consume a session and disconnect normally.
///
/// # Safety
/// handle must be a live handle returned by xmage_session_start, must not have
/// been shut down already, and must not be used by another thread during this
/// call. error_out must be null or point to writable char-pointer storage.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xmage_session_shutdown(
    handle: *mut XmageSessionHandle,
    error_out: *mut *mut c_char,
) -> i32 {
    shutdown_session_handle(handle, error_out, false)
}

/// Consume a session but preserve its tables and games until the server's
/// normal inactivity timeout, matching the original client's keep-games exit.
///
/// # Safety
/// handle must be a live handle returned by xmage_session_start, must not have
/// been shut down already, and must not be used by another thread during this
/// call. error_out must be null or point to writable char-pointer storage.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xmage_session_shutdown_keep_games_active(
    handle: *mut XmageSessionHandle,
    error_out: *mut *mut c_char,
) -> i32 {
    shutdown_session_handle(handle, error_out, true)
}

/// Release an event returned by xmage_session_next_event.
///
/// # Safety
/// event must be null or a pointer returned by xmage_session_next_event that
/// has not already been released.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xmage_event_free(event: *mut XmageOwnedEvent) {
    if event.is_null() {
        return;
    }
    let event = unsafe { Box::from_raw(event) };
    unsafe {
        free_c_string(event.method_name);
        free_c_string(event.event_kind);
        free_c_string(event.object_id);
        free_c_string(event.payload_json);
        if !event.raw_wire_bytes.is_null() {
            let raw = ptr::slice_from_raw_parts_mut(event.raw_wire_bytes, event.raw_wire_length);
            drop(Box::from_raw(raw));
        }
    }
}

/// Release an error string allocated by this API.
///
/// # Safety
/// value must be null or a pointer returned by this API that has not already
/// been released.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xmage_string_free(value: *mut c_char) {
    unsafe { free_c_string(value) };
}

unsafe fn start_session(
    options: *const XmageSessionOptions,
    error_code_out: *mut i32,
) -> Result<SessionRuntime, String> {
    set_start_error_code(error_code_out, START_ERROR_NON_RETRYABLE);
    if options.is_null() {
        return Err("session options must not be null".to_owned());
    }
    let options = unsafe { &*options };

    let primary_host = required_string(options.primary_host, "primary_host")?;
    let callback_host = optional_string(options.callback_host)?.unwrap_or_default();
    let username = required_string(options.username, "username")?;
    let password = required_string(options.password, "password")?;
    let transport_session_id =
        required_string(options.transport_session_id, "transport_session_id")?;
    let player_session_id = required_string(options.player_session_id, "player_session_id")?;
    let lease_session_id = required_string(options.lease_session_id, "lease_session_id")?;
    let lease_pinger_id = required_string(options.lease_pinger_id, "lease_pinger_id")?;
    let listener_id = required_string(options.listener_id, "listener_id")?;
    let build_time = required_string(options.client_build_time, "client_build_time")?;
    let release_info = required_string(options.client_release_info, "client_release_info")?;
    // The pinned XMage SessionManagerImpl calls restoreSessionId.isEmpty()
    // after successful login. Match the stock Java client's empty-string
    // default instead of serializing Java null when no restore ID is supplied.
    let restore_session_id = optional_string(options.restore_session_id)?.unwrap_or_default();
    let user_id_str = optional_string(options.user_id_str)?;
    let user_flag = required_string(options.user_flag, "user_flag")?;

    if options.primary_port == 0 {
        return Err("primary_port must be non-zero".to_owned());
    }

    let connect_timeout = if options.connect_timeout_ms == 0 {
        Duration::from_secs(10)
    } else {
        Duration::from_millis(u64::from(options.connect_timeout_ms))
    };
    let io_timeout = if options.io_timeout_ms == 0 {
        Duration::from_secs(30)
    } else {
        Duration::from_millis(u64::from(options.io_timeout_ms))
    };

    let primary_addresses = resolve_addresses(&primary_host, options.primary_port)?;
    let primary_config = MageServerConnectionConfig::new(primary_addresses[0])
        .with_timeouts(connect_timeout, io_timeout);
    let (primary_address, connection) =
        connect_primary_addresses(&primary_addresses, &primary_config).map_err(
            |(error, attempted)| {
                if is_retryable_primary_connect_error(&error) {
                    set_start_error_code(error_code_out, START_ERROR_RETRYABLE_TRANSPORT);
                }
                format!(
                    "primary connection failed after trying {attempted:?}: {error}"
                )
            },
        )?;

    // Derive callbackServerHost from the route to the address that actually
    // accepted the Java stream handshake, not merely the first DNS result.
    let callback_host = if callback_host.trim().is_empty() {
        UdpSocket::bind((callback_wildcard_bind_host(primary_address), 0))
            .and_then(|socket| {
                socket.connect(primary_address)?;
                socket.local_addr()
            })
            .map_err(|error| format!("could not determine local callback host: {error}"))?
            .ip()
            .to_string()
    } else {
        callback_host
    };
    let callback_port = if options.callback_port == 0 {
        let listener = TcpListener::bind((callback_host.as_str(), 0))
            .or_else(|_| {
                TcpListener::bind((callback_wildcard_bind_host(primary_address), 0))
            })
            .map_err(|error| format!("could not choose a local callback locator port: {error}"))?;
        let port = listener
            .local_addr()
            .map_err(|error| format!("could not read local callback locator port: {error}"))?
            .port();
        drop(listener);
        port
    } else {
        options.callback_port
    };
    let mut session = MageServerRpcSession::new(connection, transport_session_id);

    let (_locator_response, locator) = session
        .discover_secondary_locator()
        .map_err(|error| format!("secondary Bisocket locator discovery failed: {error}"))?;
    if locator
        .protocol
        .as_deref()
        .is_some_and(|protocol| protocol != "bisocket")
    {
        return Err(format!(
            "XMage returned unsupported callback protocol {:?} at {:?}:{}",
            locator.protocol, locator.host, locator.port
        ));
    }
    // XMage's stock Java client builds the callback Client from the primary
    // Bisocket locator. Some server builds return the secondary endpoint with
    // a null protocol field (for example, null://host:port). When the scheme is
    // absent, inherit the already-selected primary Bisocket transport; do not
    // infer any alternate protocol. An explicit non-Bisocket scheme is rejected
    // above.
    let secondary_host = locator
        .host
        .ok_or_else(|| "XMage secondary locator omitted its host".to_owned())?;
    let secondary_port = u16::try_from(locator.port)
        .ok()
        .filter(|port| *port != 0)
        .ok_or_else(|| {
            format!(
                "XMage secondary locator returned invalid port {}",
                locator.port
            )
        })?;
    let secondary_addresses = resolve_addresses(&secondary_host, secondary_port)?;

    let lease_bootstrap = session
        .establish_callback_lease(&lease_session_id, &lease_pinger_id, unix_timestamp_ms())
        .map_err(|error| format!("callback lease bootstrap failed: {error}"))?;
    if lease_bootstrap.is_exception() {
        return Err("XMage rejected the callback lease bootstrap".to_owned());
    }
    // Callback-first login can consume part of the lease period.
    let lease_established_at = Instant::now();
    let lease = CallbackLease::from_bootstrap_response(
        lease_session_id,
        lease_pinger_id,
        &player_session_id,
        &lease_bootstrap,
    );

    let secondary_address = secondary_addresses[0];
    let callback_config = CallbackTransportConfig::new(
        secondary_address,
        listener_id,
        callback_host,
        callback_port,
        player_session_id.clone(),
    )
    .with_fallback_addresses(secondary_addresses.into_iter().skip(1))
    .with_timeouts(connect_timeout, io_timeout);

    let version = ClientMageVersion::new(
        options.client_major,
        options.client_minor,
        options.client_release,
        build_time,
        release_info,
    );
    let user_data = MageUserData {
        flag_name: user_flag,
        user_id_str: user_id_str.clone().unwrap_or_default(),
        ..MageUserData::default()
    };

    let connected = match session.login_user_with_callback_transport(
        callback_config,
        UserLoginRequest {
            username: &username,
            password: &password,
            player_session_id: &player_session_id,
            restore_session_id: Some(&restore_session_id),
            version: &version,
            user_id_str: user_id_str.as_deref(),
            user_data: &user_data,
        },
    ) {
        Ok(connected) => connected,
        Err(error) => {
            if error.can_continue_primary_rpc() {
                let _ = session.disconnect_callback_lease(&lease);
            }
            return Err(format!("callback-first XMage user login failed: {error}"));
        }
    };

    let gap_timeout = if options.callback_gap_timeout_ms == 0 {
        Duration::from_secs(2)
    } else {
        Duration::from_millis(u64::from(options.callback_gap_timeout_ms))
    };
    let runtime_config = SessionRuntimeConfig::default().with_callback_gap_timeout(gap_timeout);
    SessionRuntime::start(
        session,
        connected,
        lease,
        runtime_config,
        lease_established_at,
    )
    .map_err(|error| format!("session runtime start failed: {error}"))
}

#[derive(Clone, Default)]
struct ServerLobbyOptions {
    deck_types: Vec<String>,
    draft_cubes: Vec<String>,
    game_type_options: Vec<GameTypeOption>,
    player_type_names: Vec<String>,
    test_mode: bool,
}

impl From<&ServerStateView> for ServerLobbyOptions {
    fn from(state: &ServerStateView) -> Self {
        Self {
            deck_types: state.deck_types.clone(),
            draft_cubes: state.draft_cubes.clone(),
            game_type_options: state.game_type_options.clone().unwrap_or_default(),
            player_type_names: state.player_type_names.clone().unwrap_or_default(),
            test_mode: state.test_mode,
        }
    }
}

fn lobby_options_json(state: &ServerLobbyOptions) -> String {
    let game_types: Vec<Value> = state
        .game_type_options
        .iter()
        .map(|option| {
            json!({
                "name": option.name,
                "min_players": option.min_players,
                "max_players": option.max_players,
                "num_teams": option.num_teams,
                "players_per_team": option.players_per_team,
                "use_attack_option": option.use_attack_option,
                "use_range": option.use_range,
            })
        })
        .collect();
    json!({
        "deck_types": state.deck_types,
        "draft_cubes": state.draft_cubes,
        "game_types": game_types,
        "player_types": state.player_type_names,
        "test_mode": state.test_mode,
    })
    .to_string()
}

fn is_rpc_worker_stopped(error: &SessionRuntimeError) -> bool {
    matches!(error, SessionRuntimeError::RpcWorkerStopped)
}

fn queue_rpc_result(
    state: &mut SessionState,
    result: Result<RpcCallHandle, SessionRuntimeError>,
    context: &str,
) -> Result<RpcCallHandle, String> {
    match result {
        Ok(call) => Ok(call),
        Err(error) => {
            if is_rpc_worker_stopped(&error) {
                state.runtime.mark_rpc_worker_stopped();
            }
            Err(format!("{context}: {error}"))
        }
    }
}

fn poll_rpc_worker_failure(state: &mut SessionState, error: SessionRuntimeError) -> String {
    if is_rpc_worker_stopped(&error) {
        state.runtime.mark_rpc_worker_stopped();
    }
    error.to_string()
}

fn allocate_pending_call_id(state: &mut SessionState) -> u64 {
    let mut call_id = state.next_rpc_call_id.max(1);
    while state.pending_rpc_calls.contains_key(&call_id)
        || state.pending_table_queries.contains_key(&call_id)
    {
        call_id = call_id.wrapping_add(1).max(1);
    }
    state.next_rpc_call_id = call_id.wrapping_add(1).max(1);
    call_id
}

unsafe fn enqueue_prompt_rpc(
    handle: *mut XmageSessionHandle,
    enqueue: impl FnOnce(&SessionRuntime) -> Result<RpcCallHandle, SessionRuntimeError>,
) -> Result<u64, String> {
    if handle.is_null() {
        return Err("session handle must not be null".to_owned());
    }
    let handle = unsafe { &*handle };
    let mut state = handle
        .state
        .lock()
        .map_err(|_| "session handle is poisoned".to_owned())?;
    if state.pending_rpc_calls.len() + state.pending_table_queries.len() >= MAX_PENDING_RPC_CALLS {
        return Err(format!(
            "too many outstanding session RPCs (limit {MAX_PENDING_RPC_CALLS})"
        ));
    }
    let result = enqueue(&state.runtime);
    let call = queue_rpc_result(&mut state, result, "could not queue session RPC")?;
    let call_id = allocate_pending_call_id(&mut state);
    state.pending_rpc_calls.insert(call_id, call);
    Ok(call_id)
}

unsafe fn enqueue_catalog_rpc(
    handle: *mut XmageSessionHandle,
    method: &str,
    arguments: Vec<RpcArgument>,
) -> Result<u64, String> {
    if handle.is_null() {
        return Err("session handle must not be null".to_owned());
    }
    let handle = unsafe { &*handle };
    let mut state = handle
        .state
        .lock()
        .map_err(|_| "session handle is poisoned".to_owned())?;
    if state.pending_rpc_calls.len() + state.pending_table_queries.len() >= MAX_PENDING_RPC_CALLS {
        return Err(format!(
            "too many outstanding session RPCs (limit {MAX_PENDING_RPC_CALLS})"
        ));
    }

    let result = state.runtime.call(method, arguments);
    let call = queue_rpc_result(&mut state, result, "could not queue catalog RPC")?;
    let call_id = allocate_pending_call_id(&mut state);
    state.pending_rpc_calls.insert(call_id, call);
    state.pending_catalog_methods.insert(call_id, method.to_owned());
    Ok(call_id)
}

unsafe fn enqueue_table_list_rpc(
    handle: *mut XmageSessionHandle,
) -> Result<u64, String> {
    if handle.is_null() {
        return Err("session handle must not be null".to_owned());
    }
    let handle = unsafe { &*handle };
    let mut state = handle
        .state
        .lock()
        .map_err(|_| "session handle is poisoned".to_owned())?;
    if state.pending_rpc_calls.len() + state.pending_table_queries.len() >= MAX_PENDING_RPC_CALLS {
        return Err(format!(
            "too many outstanding session RPCs (limit {MAX_PENDING_RPC_CALLS})"
        ));
    }

    let (stage, operation) = if let Some(room_id) = state.main_room_id {
        (
            "roomGetAllTables",
            state
                .runtime
                .call("roomGetAllTables", vec![RpcArgument::Uuid(room_id)]),
        )
    } else {
        ("serverGetMainRoomId", state.runtime.call("serverGetMainRoomId", vec![]))
    };
    let call = queue_rpc_result(
        &mut state,
        operation,
        &format!("could not queue {stage}"),
    )?;
    let pending_stage = if stage == "serverGetMainRoomId" {
        PendingTableQueryStage::MainRoomId(call)
    } else {
        PendingTableQueryStage::Tables(call)
    };
    let call_id = allocate_pending_call_id(&mut state);
    state.pending_table_queries.insert(
        call_id,
        PendingTableQuery {
            stage: pending_stage,
        },
    );
    Ok(call_id)
}

unsafe fn poll_created_table_rpc(
    handle: *mut XmageSessionHandle,
    call_id: u64,
) -> Result<Option<String>, String> {
    if handle.is_null() {
        return Err("session handle must not be null".to_owned());
    }
    let handle = unsafe { &*handle };
    let mut state = handle
        .state
        .lock()
        .map_err(|_| "session handle is poisoned".to_owned())?;

    let completion = {
        let call = state
            .pending_rpc_calls
            .get_mut(&call_id)
            .ok_or_else(|| format!("unknown or already completed table-create call {call_id}"))?;
        call.try_complete()
    };

    match completion {
        Ok(None) => Ok(None),
        Ok(Some(Err(error))) => {
            state.pending_rpc_calls.remove(&call_id);
            state.runtime.report_rpc_failure(&error);
            Err(format!("roomCreateTable RPC failed: {error}"))
        }
        Err(error) => {
            state.pending_rpc_calls.remove(&call_id);
            let message = poll_rpc_worker_failure(&mut state, error);
            Err(format!("roomCreateTable RPC polling failed: {message}"))
        }
        Ok(Some(Ok(response))) => {
            state.pending_rpc_calls.remove(&call_id);
            if response.is_exception() {
                let summary = response
                    .exception_summary()
                    .unwrap_or_else(|| "server returned an unspecified exception".to_owned());
                return Err(format!("XMage roomCreateTable failed: {summary}"));
            }
            let Some(result) = response.result() else {
                return Err(format!(
                    "XMage roomCreateTable returned no TableView (result=null, payload_present={}, response_session_present={})",
                    response.payload().is_some(),
                    response.envelope.session_id.is_some()
                ));
            };
            let table = project_lobby_table(&response.graph, result)
                .ok_or_else(|| "XMage roomCreateTable returned an unsupported TableView".to_owned())?;
            let table_id = table
                .table_id
                .ok_or_else(|| "XMage created a table without returning its UUID".to_owned())?;
            Ok(Some(table_id))
        }
    }
}

unsafe fn poll_catalog_rpc(
    handle: *mut XmageSessionHandle,
    call_id: u64,
) -> Result<Option<()>, String> {
    if handle.is_null() {
        return Err("session handle must not be null".to_owned());
    }
    let handle = unsafe { &*handle };
    let mut state = handle
        .state
        .lock()
        .map_err(|_| "session handle is poisoned".to_owned())?;

    let completion = {
        let call = state
            .pending_rpc_calls
            .get_mut(&call_id)
            .ok_or_else(|| format!("unknown or already completed catalog RPC call {call_id}"))?;
        call.try_complete()
    };

    match completion {
        Ok(None) => Ok(None),
        Ok(Some(Ok(response))) => {
            state.pending_rpc_calls.remove(&call_id);
            state.pending_catalog_methods.remove(&call_id);
            if response.is_exception() {
                let summary = response
                    .exception_summary()
                    .unwrap_or_else(|| "server returned an unspecified exception".to_owned());
                Err(format!("XMAGE_RPC_REJECTED: {summary}"))
            } else {
                // A Boolean false is a legitimate MageServer result for query,
                // permission and status methods; only the server exception
                // envelope indicates invocation failure at this layer.
                Ok(Some(()))
            }
        }
        Ok(Some(Err(error))) => {
            state.pending_rpc_calls.remove(&call_id);
            state.pending_catalog_methods.remove(&call_id);
            state.runtime.report_rpc_failure(&error);
            Err(error.to_string())
        }
        Err(error) => {
            state.pending_rpc_calls.remove(&call_id);
            state.pending_catalog_methods.remove(&call_id);
            Err(poll_rpc_worker_failure(&mut state, error))
        }
    }
}

unsafe fn poll_catalog_rpc_json(
    handle: *mut XmageSessionHandle,
    call_id: u64,
) -> Result<Option<String>, String> {
    if handle.is_null() {
        return Err("session handle must not be null".to_owned());
    }
    let handle = unsafe { &*handle };
    let mut state = handle
        .state
        .lock()
        .map_err(|_| "session handle is poisoned".to_owned())?;

    let completion = {
        let call = state
            .pending_rpc_calls
            .get_mut(&call_id)
            .ok_or_else(|| format!("unknown or already completed catalog RPC call {call_id}"))?;
        call.try_complete()
    };

    match completion {
        Ok(None) => Ok(None),
        Ok(Some(Ok(response))) => {
            state.pending_rpc_calls.remove(&call_id);
            let method = state.pending_catalog_methods.remove(&call_id);
            if response.is_exception() {
                let summary = response
                    .exception_summary()
                    .unwrap_or_else(|| "server returned an unspecified exception".to_owned());
                return Err(format!("XMAGE_RPC_REJECTED: {summary}"));
            }

            // Graph walking and JSON encoding can be relatively expensive.
            // Release the shared session lock first so queue/poll operations do
            // not wait behind response projection.
            drop(state);
            let mut projection = project_rpc_response(&response);
            if let Some(object) = projection.as_object_mut() {
                match method.as_deref() {
                    Some("sendDraftCardPick") => {
                        let pick = response
                            .result()
                            .and_then(|node| project_draft_pick_view(&response.graph, node));
                        object.insert(
                            "typedResult".to_owned(),
                            pick.as_ref().map(draft_pick_view_json).unwrap_or(Value::Null),
                        );
                    }
                    Some("roomGetUsers") => {
                        let rooms = response
                            .result()
                            .and_then(|node| project_room_users_list(&response.graph, node));
                        object.insert("typedResult".to_owned(), room_users_list_json(rooms.as_deref()));
                    }
                    Some("roomGetTableById" | "roomCreateTournament") => {
                        let table = response
                            .result()
                            .and_then(|node| project_lobby_table(&response.graph, node));
                        object.insert(
                            "typedResult".to_owned(),
                            table.as_ref().map(lobby_table_json).unwrap_or(Value::Null),
                        );
                    }
                    Some("roomGetFinishedMatches") => {
                        let matches = response
                            .result()
                            .and_then(|node| project_match_view_list(&response.graph, node));
                        object.insert("typedResult".to_owned(), match_view_list_json(matches.as_deref()));
                    }
                    Some("tournamentFindById") => {
                        let tournament = response
                            .result()
                            .and_then(|node| project_tournament_view(&response.graph, node));
                        object.insert(
                            "typedResult".to_owned(),
                            tournament.as_ref().map(tournament_view_json).unwrap_or(Value::Null),
                        );
                    }
                    _ => {}
                }
            }
            let json = serde_json::to_string(&projection)
                .map_err(|error| format!("could not encode RPC result projection: {error}"))?;
            if json.len() > MAX_RPC_RESULT_JSON_BYTES {
                return Err(format!(
                    "RPC result projection exceeds the {MAX_RPC_RESULT_JSON_BYTES}-byte limit"
                ));
            }
            Ok(Some(json))
        }
        Ok(Some(Err(error))) => {
            state.pending_rpc_calls.remove(&call_id);
            state.pending_catalog_methods.remove(&call_id);
            state.runtime.report_rpc_failure(&error);
            Err(error.to_string())
        }
        Err(error) => {
            state.pending_rpc_calls.remove(&call_id);
            state.pending_catalog_methods.remove(&call_id);
            Err(poll_rpc_worker_failure(&mut state, error))
        }
    }
}

unsafe fn poll_prompt_rpc(
    handle: *mut XmageSessionHandle,
    call_id: u64,
) -> Result<Option<()>, String> {
    if handle.is_null() {
        return Err("session handle must not be null".to_owned());
    }
    let handle = unsafe { &*handle };
    let mut state = handle
        .state
        .lock()
        .map_err(|_| "session handle is poisoned".to_owned())?;

    let completion = {
        let call = state
            .pending_rpc_calls
            .get_mut(&call_id)
            .ok_or_else(|| format!("unknown or already completed RPC call {call_id}"))?;
        call.try_complete()
    };

    match completion {
        Ok(None) => Ok(None),
        Ok(Some(Ok(response))) => {
            state.pending_rpc_calls.remove(&call_id);
            if response.is_exception() {
                Err("XMage rejected the prompt response with a server exception".to_owned())
            } else if response.result_boolean() == Some(false) {
                // Keep explicit server rejection distinct from transport errors:
                // owner-table rollback is safe only when the server says the join
                // did not happen, not after an ambiguous timeout.
                Err("XMAGE_RPC_REJECTED: XMage did not accept the requested session operation".to_owned())
            } else {
                Ok(Some(()))
            }
        }
        Ok(Some(Err(error))) => {
            state.pending_rpc_calls.remove(&call_id);
            state.runtime.report_rpc_failure(&error);
            Err(error.to_string())
        }
        Err(error) => {
            state.pending_rpc_calls.remove(&call_id);
            Err(poll_rpc_worker_failure(&mut state, error))
        }
    }
}

unsafe fn enqueue_start_match_rpc(
    handle: *mut XmageSessionHandle,
    player_session_id: *const c_char,
    table_id: *const c_char,
) -> Result<u64, String> {
    if handle.is_null() {
        return Err("session handle must not be null".to_owned());
    }
    let player_session_id = required_string(player_session_id, "player_session_id")?;
    let table_id = parse_uuid_string(&required_string(table_id, "table_id")?, "table_id")?;

    let handle = unsafe { &*handle };
    let mut state = handle
        .state
        .lock()
        .map_err(|_| "session handle is poisoned".to_owned())?;
    if state.pending_rpc_calls.len() + state.pending_table_queries.len() >= MAX_PENDING_RPC_CALLS {
        return Err(format!(
            "too many outstanding session RPCs (limit {MAX_PENDING_RPC_CALLS})"
        ));
    }
    let room_id = state
        .main_room_id
        .ok_or_else(|| "load the main-room table list before starting a match".to_owned())?;
    let result = state.runtime.call(
        "matchStart",
        vec![
            RpcArgument::String(player_session_id),
            RpcArgument::Uuid(room_id),
            RpcArgument::Uuid(table_id),
        ],
    );
    let call = queue_rpc_result(&mut state, result, "could not queue XMage matchStart")?;
    let call_id = allocate_pending_call_id(&mut state);
    state.pending_rpc_calls.insert(call_id, call);
    Ok(call_id)
}

unsafe fn enqueue_match_quit_rpc(
    handle: *mut XmageSessionHandle,
    game_id: *const c_char,
    player_session_id: *const c_char,
) -> Result<u64, String> {
    if handle.is_null() {
        return Err("session handle must not be null".to_owned());
    }
    let (game_id, player_session_id) = prompt_identity(game_id, player_session_id)?;
    let handle = unsafe { &*handle };
    let mut state = handle
        .state
        .lock()
        .map_err(|_| "session handle is poisoned".to_owned())?;
    if state.pending_rpc_calls.len() + state.pending_table_queries.len() >= MAX_PENDING_RPC_CALLS {
        return Err(format!(
            "too many outstanding session RPCs (limit {MAX_PENDING_RPC_CALLS})"
        ));
    }
    let result = state.runtime.call(
        "matchQuit",
        vec![
            RpcArgument::Uuid(game_id),
            RpcArgument::String(player_session_id),
        ],
    );
    let call = queue_rpc_result(&mut state, result, "could not queue XMage matchQuit")?;
    let call_id = allocate_pending_call_id(&mut state);
    state.pending_rpc_calls.insert(call_id, call);
    Ok(call_id)
}

unsafe fn enqueue_watch_table_rpc(
    handle: *mut XmageSessionHandle,
    player_session_id: *const c_char,
    table_id: *const c_char,
) -> Result<u64, String> {
    if handle.is_null() {
        return Err("session handle must not be null".to_owned());
    }
    let player_session_id = required_string(player_session_id, "player_session_id")?;
    let table_id = parse_uuid_string(&required_string(table_id, "table_id")?, "table_id")?;
    let handle = unsafe { &*handle };
    let mut state = handle
        .state
        .lock()
        .map_err(|_| "session handle is poisoned".to_owned())?;
    if state.pending_rpc_calls.len() + state.pending_table_queries.len() >= MAX_PENDING_RPC_CALLS {
        return Err(format!(
            "too many outstanding session RPCs (limit {MAX_PENDING_RPC_CALLS})"
        ));
    }
    let room_id = state
        .main_room_id
        .ok_or_else(|| "load the main-room table list before watching a table".to_owned())?;
    let result = state.runtime.call(
        "roomWatchTable",
        vec![
            RpcArgument::String(player_session_id),
            RpcArgument::Uuid(room_id),
            RpcArgument::Uuid(table_id),
        ],
    );
    let call = queue_rpc_result(
        &mut state,
        result,
        "could not queue XMage roomWatchTable",
    )?;
    let call_id = allocate_pending_call_id(&mut state);
    state.pending_rpc_calls.insert(call_id, call);
    Ok(call_id)
}

unsafe fn enqueue_leave_table_rpc(
    handle: *mut XmageSessionHandle,
    player_session_id: *const c_char,
    table_id: *const c_char,
) -> Result<u64, String> {
    if handle.is_null() {
        return Err("session handle must not be null".to_owned());
    }
    let player_session_id = required_string(player_session_id, "player_session_id")?;
    let table_id = parse_uuid_string(&required_string(table_id, "table_id")?, "table_id")?;

    let handle = unsafe { &*handle };
    let mut state = handle
        .state
        .lock()
        .map_err(|_| "session handle is poisoned".to_owned())?;
    if state.pending_rpc_calls.len() + state.pending_table_queries.len() >= MAX_PENDING_RPC_CALLS {
        return Err(format!(
            "too many outstanding session RPCs (limit {MAX_PENDING_RPC_CALLS})"
        ));
    }
    let room_id = state
        .main_room_id
        .ok_or_else(|| "load the main-room table list before leaving a table".to_owned())?;
    let result = state.runtime.call(
        "roomLeaveTableOrTournament",
        vec![
            RpcArgument::String(player_session_id),
            RpcArgument::Uuid(room_id),
            RpcArgument::Uuid(table_id),
        ],
    );
    let call = queue_rpc_result(
        &mut state,
        result,
        "could not queue XMage roomLeaveTableOrTournament",
    )?;
    let call_id = allocate_pending_call_id(&mut state);
    state.pending_rpc_calls.insert(call_id, call);
    Ok(call_id)
}

unsafe fn enqueue_remove_table_rpc(
    handle: *mut XmageSessionHandle,
    player_session_id: *const c_char,
    table_id: *const c_char,
) -> Result<u64, String> {
    if handle.is_null() {
        return Err("session handle must not be null".to_owned());
    }
    let player_session_id = required_string(player_session_id, "player_session_id")?;
    let table_id = parse_uuid_string(&required_string(table_id, "table_id")?, "table_id")?;

    let handle = unsafe { &*handle };
    let mut state = handle
        .state
        .lock()
        .map_err(|_| "session handle is poisoned".to_owned())?;
    if state.pending_rpc_calls.len() + state.pending_table_queries.len() >= MAX_PENDING_RPC_CALLS {
        return Err(format!(
            "too many outstanding session RPCs (limit {MAX_PENDING_RPC_CALLS})"
        ));
    }
    let room_id = state
        .main_room_id
        .ok_or_else(|| "load the main-room table list before removing a table".to_owned())?;
    let result = state.runtime.call(
        "tableRemove",
        vec![
            RpcArgument::String(player_session_id),
            RpcArgument::Uuid(room_id),
            RpcArgument::Uuid(table_id),
        ],
    );
    let call = queue_rpc_result(&mut state, result, "could not queue XMage tableRemove")?;
    let call_id = allocate_pending_call_id(&mut state);
    state.pending_rpc_calls.insert(call_id, call);
    Ok(call_id)
}

fn is_limited_deck_type(deck_type: &str) -> bool {
    deck_type.starts_with("Limited")
        || deck_type.starts_with("Variant Magic - Freeform Unlimited Commander")
}

fn default_table_player_count(game_type: &GameTypeOption) -> usize {
    // Stock NewTableDialog restores its saved player count (default 2), then
    // clamps it to the server-advertised limits for the selected game type.
    let minimum = game_type.min_players.clamp(1, 16);
    let maximum = game_type.max_players.clamp(minimum, 16);
    2_i32.clamp(minimum, maximum) as usize
}

fn validate_total_deck_size(
    cards: &[DeckCardEntry],
    sideboard: &[DeckCardEntry],
) -> Result<(), String> {
    let total_cards = cards
        .iter()
        .chain(sideboard.iter())
        .try_fold(0_i32, |total, card| total.checked_add(card.amount))
        .ok_or_else(|| "deck card count overflowed".to_owned())?;
    if total_cards > MAX_DECK_CARDS {
        return Err(format!(
            "deck submission exceeds XMage's {MAX_DECK_CARDS}-card server limit"
        ));
    }
    Ok(())
}

#[derive(serde::Deserialize, Default)]
#[serde(default, deny_unknown_fields, rename_all = "camelCase")]
struct LimitedOptionsArgumentPayload {
    construction_time: i32,
    is_jumpstart: bool,
    is_random: bool,
    is_reshuffled: bool,
    is_rich_man: bool,
    number_boosters: i32,
    draft_cube_name: Option<String>,
    jumpstart_packs: Option<String>,
    sets: Vec<String>,
}

impl From<LimitedOptionsArgumentPayload> for LimitedOptionsConfig {
    fn from(value: LimitedOptionsArgumentPayload) -> Self {
        Self {
            construction_time: value.construction_time,
            is_jumpstart: value.is_jumpstart,
            is_random: value.is_random,
            is_reshuffled: value.is_reshuffled,
            is_rich_man: value.is_rich_man,
            number_boosters: value.number_boosters,
            draft_cube_name: value.draft_cube_name,
            jumpstart_packs: value.jumpstart_packs,
            sets: value.sets,
        }
    }
}

#[derive(serde::Deserialize)]
#[serde(default, deny_unknown_fields, rename_all = "camelCase")]
struct TournamentOptionsArgumentPayload {
    minimum_rating: i32,
    number_rounds: i32,
    plane_chase: bool,
    quit_ratio: i32,
    watching_allowed: bool,
    limited_options: Option<LimitedOptionsArgumentPayload>,
    match_options: MatchOptionsArgumentPayload,
    name: String,
    password: Option<String>,
    player_types: Vec<String>,
    tournament_type: String,
}

impl Default for TournamentOptionsArgumentPayload {
    fn default() -> Self {
        Self {
            minimum_rating: 0,
            number_rounds: 0,
            plane_chase: false,
            quit_ratio: 0,
            watching_allowed: true,
            limited_options: None,
            match_options: MatchOptionsArgumentPayload { name: String::new(), ..MatchOptionsArgumentPayload::default() },
            name: String::new(),
            password: None,
            player_types: Vec::new(),
            tournament_type: String::new(),
        }
    }
}

impl From<TournamentOptionsArgumentPayload> for TournamentOptionsConfig {
    fn from(value: TournamentOptionsArgumentPayload) -> Self {
        Self {
            minimum_rating: value.minimum_rating,
            number_rounds: value.number_rounds,
            plane_chase: value.plane_chase,
            quit_ratio: value.quit_ratio,
            watching_allowed: value.watching_allowed,
            limited_options: value.limited_options.map(Into::into),
            match_options: value.match_options.into(),
            name: value.name,
            password: value.password,
            player_types: value.player_types,
            tournament_type: value.tournament_type,
        }
    }
}

#[derive(serde::Deserialize)]
#[serde(default, deny_unknown_fields, rename_all = "camelCase")]
struct MatchOptionsArgumentPayload {
    name: String,
    password: Option<String>,
    game_type: String,
    deck_type: String,
    player_types: Vec<String>,
    skill_level: String,
    match_time_limit: String,
    match_buffer_time: String,
    mulligan_type: String,
    rated: bool,
    spectators_allowed: bool,
    limited: bool,
    multi_player: bool,
    wins_needed: i32,
}

impl Default for MatchOptionsArgumentPayload {
    fn default() -> Self {
        Self {
            name: "Untitled".into(),
            password: None,
            game_type: "Two Player Duel".into(),
            deck_type: "Constructed - Freeform".into(),
            player_types: vec!["HUMAN".into(), "HUMAN".into()],
            skill_level: "CASUAL".into(),
            match_time_limit: STOCK_NEW_TABLE_MATCH_TIME_LIMIT.into(),
            match_buffer_time: "NONE".into(),
            mulligan_type: "GAME_DEFAULT".into(),
            rated: false,
            spectators_allowed: true,
            limited: false,
            multi_player: false,
            wins_needed: 2,
        }
    }
}

impl From<MatchOptionsArgumentPayload> for MatchOptionsConfig {
    fn from(value: MatchOptionsArgumentPayload) -> Self {
        Self {
            name: value.name,
            password: value.password,
            game_type: value.game_type,
            deck_type: value.deck_type,
            player_types: value.player_types,
            skill_level: value.skill_level,
            match_time_limit: value.match_time_limit,
            match_buffer_time: value.match_buffer_time,
            mulligan_type: value.mulligan_type,
            rated: value.rated,
            spectators_allowed: value.spectators_allowed,
            limited: value.limited,
            multi_player: value.multi_player,
            wins_needed: value.wins_needed,
        }
    }
}

#[derive(serde::Deserialize)]
#[serde(default, deny_unknown_fields, rename_all = "camelCase")]
struct UserDataArgumentPayload {
    avatar_id: i32,
    allow_request_show_hand_cards: bool,
    confirm_empty_mana_pool: bool,
    user_skip_priority_steps: UserSkipPriorityStepsArgumentPayload,
    flag_name: String,
    ask_move_to_grave_order: bool,
    mana_pool_automatic: bool,
    mana_pool_automatic_restricted: bool,
    pass_priority_cast: bool,
    pass_priority_activation: bool,
    auto_order_trigger: bool,
    auto_target_level: i32,
    use_same_settings_for_replacement_effects: bool,
    use_first_mana_ability: bool,
    user_id_str: String,
}

impl Default for UserDataArgumentPayload {
    fn default() -> Self {
        let value = MageUserData::default();
        Self {
            avatar_id: value.avatar_id,
            allow_request_show_hand_cards: value.allow_request_show_hand_cards,
            confirm_empty_mana_pool: value.confirm_empty_mana_pool,
            user_skip_priority_steps: value.user_skip_priority_steps.into(),
            flag_name: value.flag_name,
            ask_move_to_grave_order: value.ask_move_to_grave_order,
            mana_pool_automatic: value.mana_pool_automatic,
            mana_pool_automatic_restricted: value.mana_pool_automatic_restricted,
            pass_priority_cast: value.pass_priority_cast,
            pass_priority_activation: value.pass_priority_activation,
            auto_order_trigger: value.auto_order_trigger,
            auto_target_level: value.auto_target_level,
            use_same_settings_for_replacement_effects: value.use_same_settings_for_replacement_effects,
            use_first_mana_ability: value.use_first_mana_ability,
            user_id_str: value.user_id_str,
        }
    }
}

impl From<UserDataArgumentPayload> for MageUserData {
    fn from(value: UserDataArgumentPayload) -> Self {
        Self {
            avatar_id: value.avatar_id,
            allow_request_show_hand_cards: value.allow_request_show_hand_cards,
            confirm_empty_mana_pool: value.confirm_empty_mana_pool,
            user_skip_priority_steps: value.user_skip_priority_steps.into(),
            flag_name: value.flag_name,
            ask_move_to_grave_order: value.ask_move_to_grave_order,
            mana_pool_automatic: value.mana_pool_automatic,
            mana_pool_automatic_restricted: value.mana_pool_automatic_restricted,
            pass_priority_cast: value.pass_priority_cast,
            pass_priority_activation: value.pass_priority_activation,
            auto_order_trigger: value.auto_order_trigger,
            auto_target_level: value.auto_target_level,
            use_same_settings_for_replacement_effects: value.use_same_settings_for_replacement_effects,
            use_first_mana_ability: value.use_first_mana_ability,
            user_id_str: value.user_id_str,
        }
    }
}

#[derive(serde::Deserialize)]
#[serde(default, deny_unknown_fields, rename_all = "camelCase")]
struct UserSkipPriorityStepsArgumentPayload {
    stop_on_declare_attackers: bool,
    stop_on_declare_blockers_with_zero_permanents: bool,
    stop_on_declare_blockers_with_any_permanents: bool,
    stop_on_all_main_phases: bool,
    stop_on_all_end_phases: bool,
    stop_on_stack_new_objects: bool,
    opponent_turn: SkipPriorityStepsArgumentPayload,
    your_turn: SkipPriorityStepsArgumentPayload,
}

impl Default for UserSkipPriorityStepsArgumentPayload {
    fn default() -> Self {
        let value = UserSkipPriorityStepsSettings::default();
        Self {
            stop_on_declare_attackers: value.stop_on_declare_attackers,
            stop_on_declare_blockers_with_zero_permanents: value.stop_on_declare_blockers_with_zero_permanents,
            stop_on_declare_blockers_with_any_permanents: value.stop_on_declare_blockers_with_any_permanents,
            stop_on_all_main_phases: value.stop_on_all_main_phases,
            stop_on_all_end_phases: value.stop_on_all_end_phases,
            stop_on_stack_new_objects: value.stop_on_stack_new_objects,
            opponent_turn: value.opponent_turn.into(),
            your_turn: value.your_turn.into(),
        }
    }
}

impl From<UserSkipPriorityStepsSettings> for UserSkipPriorityStepsArgumentPayload {
    fn from(value: UserSkipPriorityStepsSettings) -> Self {
        Self {
            stop_on_declare_attackers: value.stop_on_declare_attackers,
            stop_on_declare_blockers_with_zero_permanents: value.stop_on_declare_blockers_with_zero_permanents,
            stop_on_declare_blockers_with_any_permanents: value.stop_on_declare_blockers_with_any_permanents,
            stop_on_all_main_phases: value.stop_on_all_main_phases,
            stop_on_all_end_phases: value.stop_on_all_end_phases,
            stop_on_stack_new_objects: value.stop_on_stack_new_objects,
            opponent_turn: value.opponent_turn.into(),
            your_turn: value.your_turn.into(),
        }
    }
}

impl From<UserSkipPriorityStepsArgumentPayload> for UserSkipPriorityStepsSettings {
    fn from(value: UserSkipPriorityStepsArgumentPayload) -> Self {
        Self {
            stop_on_declare_attackers: value.stop_on_declare_attackers,
            stop_on_declare_blockers_with_zero_permanents: value.stop_on_declare_blockers_with_zero_permanents,
            stop_on_declare_blockers_with_any_permanents: value.stop_on_declare_blockers_with_any_permanents,
            stop_on_all_main_phases: value.stop_on_all_main_phases,
            stop_on_all_end_phases: value.stop_on_all_end_phases,
            stop_on_stack_new_objects: value.stop_on_stack_new_objects,
            opponent_turn: value.opponent_turn.into(),
            your_turn: value.your_turn.into(),
        }
    }
}

#[derive(serde::Deserialize)]
#[serde(default, deny_unknown_fields, rename_all = "camelCase")]
struct SkipPriorityStepsArgumentPayload {
    upkeep: bool,
    draw: bool,
    main1: bool,
    before_combat: bool,
    end_of_combat: bool,
    main2: bool,
    end_of_turn: bool,
}

impl Default for SkipPriorityStepsArgumentPayload {
    fn default() -> Self {
        let value = SkipPriorityStepsSettings::default();
        Self {
            upkeep: value.upkeep,
            draw: value.draw,
            main1: value.main1,
            before_combat: value.before_combat,
            end_of_combat: value.end_of_combat,
            main2: value.main2,
            end_of_turn: value.end_of_turn,
        }
    }
}

impl From<SkipPriorityStepsSettings> for SkipPriorityStepsArgumentPayload {
    fn from(value: SkipPriorityStepsSettings) -> Self {
        Self {
            upkeep: value.upkeep,
            draw: value.draw,
            main1: value.main1,
            before_combat: value.before_combat,
            end_of_combat: value.end_of_combat,
            main2: value.main2,
            end_of_turn: value.end_of_turn,
        }
    }
}

impl From<SkipPriorityStepsArgumentPayload> for SkipPriorityStepsSettings {
    fn from(value: SkipPriorityStepsArgumentPayload) -> Self {
        Self {
            upkeep: value.upkeep,
            draw: value.draw,
            main1: value.main1,
            before_combat: value.before_combat,
            end_of_combat: value.end_of_combat,
            main2: value.main2,
            end_of_turn: value.end_of_turn,
        }
    }
}

#[derive(serde::Deserialize)]
#[serde(deny_unknown_fields)]
struct DeckCardListsArgumentPayload {
    #[serde(rename = "type")]
    kind: String,
    name: String,
    author: String,
    cards: Vec<DeckSubmissionCardPayload>,
    sideboard: Vec<DeckSubmissionCardPayload>,
}

#[derive(serde::Deserialize)]
struct DeckSubmissionPayload {
    name: String,
    author: String,
    cards: Vec<DeckSubmissionCardPayload>,
    sideboard: Vec<DeckSubmissionCardPayload>,
}

#[derive(serde::Deserialize)]
#[serde(deny_unknown_fields)]
struct DeckSubmissionCardPayload {
    amount: i32,
    card_name: String,
    set_code: String,
    card_number: String,
}

impl TryFrom<DeckSubmissionCardPayload> for DeckCardEntry {
    type Error = String;

    fn try_from(value: DeckSubmissionCardPayload) -> Result<Self, Self::Error> {
        if value.amount <= 0 {
            return Err(format!("card '{}' has an invalid quantity", value.card_name));
        }
        let card_name = value.card_name.trim().to_owned();
        let set_code = value.set_code.trim().to_owned();
        let card_number = value.card_number.trim().to_owned();
        if card_name.is_empty() || set_code.is_empty() || card_number.is_empty() {
            return Err("every deck entry needs a card name, set code, and collector number".to_owned());
        }
        Ok(Self {
            amount: value.amount,
            card_name,
            set_code,
            card_number,
        })
    }
}

unsafe fn enqueue_join_table_rpc(
    handle: *mut XmageSessionHandle,
    player_session_id: *const c_char,
    table_id: *const c_char,
    player_name: *const c_char,
    deck_json: *const c_char,
    password: *const c_char,
) -> Result<u64, String> {
    if handle.is_null() {
        return Err("session handle must not be null".to_owned());
    }
    let player_session_id = required_string(player_session_id, "player_session_id")?;
    let table_id = parse_uuid_string(&required_string(table_id, "table_id")?, "table_id")?;
    let player_name = required_string(player_name, "player_name")?.trim().to_owned();
    if player_name.is_empty() {
        return Err("player name must not be empty".to_owned());
    }
    let deck_json = required_string(deck_json, "deck_json")?;
    if deck_json.len() > 512 * 1024 {
        return Err("deck submission exceeds the 512 KB limit".to_owned());
    }
    let password = optional_string(password)?.unwrap_or_default();
    let payload: DeckSubmissionPayload = serde_json::from_str(&deck_json)
        .map_err(|error| format!("invalid deck submission JSON: {error}"))?;
    let deck_name = payload.name.trim().to_owned();
    let author = payload.author.trim().to_owned();
    if deck_name.is_empty() {
        return Err("deck name must not be empty".to_owned());
    }
    if payload.cards.is_empty() {
        return Err("the main deck must contain at least one card".to_owned());
    }
    if payload.cards.len() + payload.sideboard.len() > MAX_DECK_CARDS as usize {
        return Err("deck submission contains too many distinct card entries".to_owned());
    }

    let cards: Vec<DeckCardEntry> = payload
        .cards
        .into_iter()
        .map(DeckCardEntry::try_from)
        .collect::<Result<_, _>>()?;
    let sideboard: Vec<DeckCardEntry> = payload
        .sideboard
        .into_iter()
        .map(DeckCardEntry::try_from)
        .collect::<Result<_, _>>()?;
    validate_total_deck_size(&cards, &sideboard)?;

    let handle = unsafe { &*handle };
    let mut state = handle
        .state
        .lock()
        .map_err(|_| "session handle is poisoned".to_owned())?;
    if state.pending_rpc_calls.len() + state.pending_table_queries.len() >= MAX_PENDING_RPC_CALLS {
        return Err(format!(
            "too many outstanding session RPCs (limit {MAX_PENDING_RPC_CALLS})"
        ));
    }
    let room_id = state
        .main_room_id
        .ok_or_else(|| "load the main-room table list before joining a table".to_owned())?;
    if !state.lobby_options.player_type_names.iter().any(|name| name == "HUMAN") {
        return Err("the server did not advertise the HUMAN player type".to_owned());
    }

    let mut builder = InvocationBuilder::new();
    let deck_node = builder
        .add_deck_card_lists(&deck_name, &author, &cards, &sideboard)
        .map_err(|error| format!("could not serialize DeckCardLists: {error}"))?;
    let result = state.runtime.call_with_builder(
        builder,
        "roomJoinTable",
        vec![
            RpcArgument::String(player_session_id),
            RpcArgument::Uuid(room_id),
            RpcArgument::Uuid(table_id),
            RpcArgument::String(player_name),
            RpcArgument::Enum {
                class_name: "mage.players.PlayerType".to_owned(),
                constant: "HUMAN".to_owned(),
            },
            RpcArgument::Integer(1),
            RpcArgument::Existing(deck_node),
            RpcArgument::String(password),
        ],
    );
    let call = queue_rpc_result(&mut state, result, "could not queue roomJoinTable")?;
    let call_id = allocate_pending_call_id(&mut state);
    state.pending_rpc_calls.insert(call_id, call);
    Ok(call_id)
}

unsafe fn enqueue_create_table_rpc(
    handle: *mut XmageSessionHandle,
    player_session_id: *const c_char,
    table_name: *const c_char,
    game_type_name: *const c_char,
    deck_type_name: *const c_char,
    password: *const c_char,
) -> Result<u64, String> {
    if handle.is_null() {
        return Err("session handle must not be null".to_owned());
    }
    let player_session_id = required_string(player_session_id, "player_session_id")?;
    let table_name = required_string(table_name, "table_name")?.trim().to_owned();
    if table_name.is_empty() {
        return Err("table name must not be empty".to_owned());
    }
    let game_type_name = required_string(game_type_name, "game_type")?;
    let deck_type_name = required_string(deck_type_name, "deck_type")?;
    let password = optional_string(password)?.filter(|value| !value.is_empty());

    let handle = unsafe { &*handle };
    let mut state = handle
        .state
        .lock()
        .map_err(|_| "session handle is poisoned".to_owned())?;
    if state.pending_rpc_calls.len() + state.pending_table_queries.len() >= MAX_PENDING_RPC_CALLS {
        return Err(format!(
            "too many outstanding session RPCs (limit {MAX_PENDING_RPC_CALLS})"
        ));
    }
    let room_id = state
        .main_room_id
        .ok_or_else(|| "load the main-room table list before creating a table".to_owned())?;
    if !state.lobby_options.player_type_names.iter().any(|name| name == "HUMAN") {
        return Err("the server did not advertise the HUMAN player type".to_owned());
    }
    if !state.lobby_options.deck_types.iter().any(|name| name == &deck_type_name) {
        return Err(format!("deck type '{deck_type_name}' was not advertised by this server"));
    }
    let game_type = state
        .lobby_options
        .game_type_options
        .iter()
        .find(|option| option.name == game_type_name)
        .ok_or_else(|| format!("game type '{game_type_name}' was not advertised by this server"))?;
    // Stock NewTableDialog derives this flag from the chosen deck type.
    let limited = is_limited_deck_type(&deck_type_name);
    let seats = default_table_player_count(game_type);
    let options = MatchOptionsConfig {
        name: table_name,
        password,
        game_type: game_type_name,
        deck_type: deck_type_name,
        player_types: vec!["HUMAN".to_owned(); seats],
        skill_level: "CASUAL".to_owned(),
        match_time_limit: STOCK_NEW_TABLE_MATCH_TIME_LIMIT.to_owned(),
        match_buffer_time: "NONE".to_owned(),
        mulligan_type: "GAME_DEFAULT".to_owned(),
        rated: false,
        spectators_allowed: true,
        limited,
        multi_player: false,
        wins_needed: 2,
    };
    let mut builder = InvocationBuilder::new();
    let options_node = builder
        .add_match_options(&options)
        .map_err(|error| format!("could not serialize MatchOptions: {error}"))?;
    let result = state.runtime.call_with_builder(
        builder,
        "roomCreateTable",
        vec![
            RpcArgument::String(player_session_id),
            RpcArgument::Uuid(room_id),
            RpcArgument::Existing(options_node),
        ],
    );
    let call = queue_rpc_result(&mut state, result, "could not queue roomCreateTable")?;
    let call_id = allocate_pending_call_id(&mut state);
    state.pending_rpc_calls.insert(call_id, call);
    Ok(call_id)
}

fn lobby_table_json(table: &LobbyTableSummary) -> Value {
    let seats: Vec<Value> = table
        .seats
        .iter()
        .map(|seat| match seat {
            None => Value::Null,
            Some(seat) => json!({
                "player_id": seat.player_id,
                "player_id_node": node_id(seat.player_id_node),
                "player_name": seat.player_name,
                "player_type": seat.player_type,
                "flag_name": seat.flag_name,
                "history": seat.history,
                "general_rating": seat.general_rating,
                "limited_rating": seat.limited_rating,
                "constructed_rating": seat.constructed_rating,
            }),
        })
        .collect();

    json!({
        "table_id": table.table_id,
        "table_id_node": node_id(table.table_id_node),
        "table_name": table.table_name,
        "table_state": table.table_state,
        "table_state_text": table.table_state_text,
        "game_type": table.game_type,
        "deck_type": table.deck_type,
        "controller_name": table.controller_name,
        "additional_info_full": table.additional_info_full,
        "additional_info_short": table.additional_info_short,
        "create_time_node": node_id(table.create_time),
        "games_node": node_id(table.games),
        "games": table.games_uuids,
        "minimum_rating": table.minimum_rating,
        "quit_ratio": table.quit_ratio,
        "seats_info": table.seats_info,
        "skill_level": table.skill_level,
        "is_tournament": table.is_tournament,
        "limited": table.limited,
        "passworded": table.passworded,
        "rated": table.rated,
        "spectators_allowed": table.spectators_allowed,
        "seats": seats,
    })
}

fn lobby_tables_json(tables: &[LobbyTableSummary]) -> Result<String, String> {
    let values = tables.iter().map(lobby_table_json).collect::<Vec<_>>();
    serde_json::to_string(&values)
        .map_err(|error| format!("could not encode XMage table list: {error}"))
}

unsafe fn poll_table_list_rpc(
    handle: *mut XmageSessionHandle,
    call_id: u64,
) -> Result<Option<String>, String> {
    if handle.is_null() {
        return Err("session handle must not be null".to_owned());
    }
    let handle = unsafe { &*handle };
    let mut state = handle
        .state
        .lock()
        .map_err(|_| "session handle is poisoned".to_owned())?;

    let is_main_room_lookup = match state.pending_table_queries.get(&call_id) {
        Some(pending) => matches!(&pending.stage, PendingTableQueryStage::MainRoomId(_)),
        None => return Err(format!("unknown or already completed table query {call_id}")),
    };
    let completion = {
        let pending = state
            .pending_table_queries
            .get_mut(&call_id)
            .expect("pending table query checked above");
        match &mut pending.stage {
            PendingTableQueryStage::MainRoomId(call)
            | PendingTableQueryStage::Tables(call) => call.try_complete(),
        }
    };

    match completion {
        Ok(None) => Ok(None),
        Err(error) => {
            state.pending_table_queries.remove(&call_id);
            Err(poll_rpc_worker_failure(&mut state, error))
        }
        Ok(Some(Err(error))) => {
            state.pending_table_queries.remove(&call_id);
            state.runtime.report_rpc_failure(&error);
            Err(error.to_string())
        }
        Ok(Some(Ok(response))) => {
            if response.is_exception() {
                let operation = if is_main_room_lookup {
                    "serverGetMainRoomId"
                } else {
                    "roomGetAllTables"
                };
                let summary = response
                    .exception_summary()
                    .unwrap_or_else(|| "server returned an unspecified exception".to_owned());
                state.pending_table_queries.remove(&call_id);
                return Err(format!("XMage {operation} failed: {summary}"));
            }

            if is_main_room_lookup {
                let Some(room_id) = response.result_uuid() else {
                    state.pending_table_queries.remove(&call_id);
                    return Err(
                        "XMage serverGetMainRoomId returned no java.util.UUID result".to_owned(),
                    );
                };
                let tables_call = match state.runtime.call(
                    "roomGetAllTables",
                    vec![RpcArgument::Uuid(room_id)],
                ) {
                    Ok(call) => call,
                    Err(error) => {
                        state.pending_table_queries.remove(&call_id);
                        let message = poll_rpc_worker_failure(&mut state, error);
                        return Err(format!("could not queue XMage roomGetAllTables: {message}"));
                    }
                };
                state.main_room_id = Some(room_id);
                if let Some(pending) = state.pending_table_queries.get_mut(&call_id) {
                    pending.stage = PendingTableQueryStage::Tables(tables_call);
                }
                return Ok(None);
            }

            let Some(result_node) = response.result() else {
                state.pending_table_queries.remove(&call_id);
                return Err("XMage roomGetAllTables returned no result".to_owned());
            };
            let Some(tables) = project_lobby_table_list(&response.graph, result_node) else {
                state.pending_table_queries.remove(&call_id);
                return Err(
                    "XMage roomGetAllTables returned an unsupported table-list graph".to_owned(),
                );
            };
            let json = lobby_tables_json(&tables)?;
            state.pending_table_queries.remove(&call_id);
            Ok(Some(json))
        }
    }
}

fn parse_rpc_arguments_json(value: &str) -> Result<Vec<RpcArgument>, String> {
    if value.len() > MAX_RPC_ARGUMENT_JSON_BYTES {
        return Err(format!(
            "arguments_json exceeds the {}-byte limit",
            MAX_RPC_ARGUMENT_JSON_BYTES
        ));
    }
    let values: Vec<Value> = serde_json::from_str(value)
        .map_err(|error| format!("arguments_json must be a JSON array: {error}"))?;
    if values.len() > MAX_RPC_ARGUMENTS {
        return Err(format!(
            "RPC argument count exceeds the {MAX_RPC_ARGUMENTS}-argument limit"
        ));
    }

    values
        .into_iter()
        .enumerate()
        .map(|(index, value)| {
            let object = value.as_object().ok_or_else(|| {
                format!("RPC argument {index} must be a tagged JSON object")
            })?;
            let kind = object
                .get("type")
                .and_then(Value::as_str)
                .ok_or_else(|| format!("RPC argument {index} is missing string field 'type'"))?;
            let exact_fields = |expected: &[&str]| {
                object.len() == expected.len()
                    && expected.iter().all(|field| object.contains_key(*field))
            };
            let string_value = || {
                object
                    .get("value")
                    .and_then(Value::as_str)
                    .map(str::to_owned)
                    .ok_or_else(|| format!("RPC argument {index} requires string field 'value'"))
            };

            match kind {
                "null" if exact_fields(&["type"]) => Ok(RpcArgument::Null),
                "string" if exact_fields(&["type", "value"]) => {
                    Ok(RpcArgument::String(string_value()?))
                }
                "boolean" if exact_fields(&["type", "value"]) => {
                    let value = object
                        .get("value")
                        .and_then(Value::as_bool)
                        .ok_or_else(|| format!("RPC argument {index} requires Boolean field 'value'"))?;
                    Ok(RpcArgument::Boolean(value))
                }
                "integer" if exact_fields(&["type", "value"]) => {
                    let value = object
                        .get("value")
                        .and_then(Value::as_i64)
                        .and_then(|value| i32::try_from(value).ok())
                        .ok_or_else(|| format!("RPC argument {index} requires a 32-bit integer 'value'"))?;
                    Ok(RpcArgument::Integer(value))
                }
                "long" if exact_fields(&["type", "value"]) => {
                    let value = object
                        .get("value")
                        .and_then(Value::as_i64)
                        .ok_or_else(|| format!("RPC argument {index} requires a 64-bit integer 'value'"))?;
                    Ok(RpcArgument::Long(value))
                }
                "uuid" if exact_fields(&["type", "value"]) => {
                    Ok(RpcArgument::Uuid(parse_uuid_string(&string_value()?, "value")?))
                }
                "uuidSet" if exact_fields(&["type", "value"]) => {
                    let values = object
                        .get("value")
                        .and_then(Value::as_array)
                        .ok_or_else(|| format!("RPC argument {index} requires an array field 'value'"))?;
                    if values.len() > MAX_RPC_SET_ITEMS {
                        return Err(format!(
                            "RPC argument {index} UUID set exceeds the {MAX_RPC_SET_ITEMS}-item limit"
                        ));
                    }
                    let mut unique = std::collections::HashSet::with_capacity(values.len());
                    let mut uuids = Vec::with_capacity(values.len());
                    for (item_index, value) in values.iter().enumerate() {
                        let value = value.as_str().ok_or_else(|| {
                            format!("RPC argument {index} UUID set item {item_index} must be a string")
                        })?;
                        let uuid = parse_uuid_string(value, "value[]")?;
                        if !unique.insert(uuid) {
                            return Err(format!(
                                "RPC argument {index} UUID set contains duplicate UUID at item {item_index}"
                            ));
                        }
                        uuids.push(uuid);
                    }
                    Ok(RpcArgument::UuidSet(uuids))
                }
                "mageVersion" if exact_fields(&[
                    "type", "major", "minor", "release", "buildTime", "releaseInfo"
                ]) => {
                    let integer = |field: &str| {
                        object
                            .get(field)
                            .and_then(Value::as_i64)
                            .and_then(|value| i32::try_from(value).ok())
                            .ok_or_else(|| format!(
                                "RPC argument {index} requires a 32-bit integer field '{field}'"
                            ))
                    };
                    let text = |field: &str| {
                        object
                            .get(field)
                            .and_then(Value::as_str)
                            .filter(|value| value.len() <= 256)
                            .map(str::to_owned)
                            .ok_or_else(|| format!(
                                "RPC argument {index} requires a string field '{field}' of at most 256 bytes"
                            ))
                    };
                    Ok(RpcArgument::MageVersion {
                        major: integer("major")?,
                        minor: integer("minor")?,
                        release: integer("release")?,
                        build_time: text("buildTime")?,
                        release_info: text("releaseInfo")?,
                    })
                }
                "tournamentOptions" if exact_fields(&["type", "value"]) => {
                    let value = object
                        .get("value")
                        .cloned()
                        .ok_or_else(|| format!("RPC argument {index} requires object field 'value'"))?;
                    let payload: TournamentOptionsArgumentPayload =
                        serde_json::from_value(value).map_err(|error| {
                            format!("RPC argument {index} has an invalid TournamentOptions payload: {error}")
                        })?;
                    if payload.name.trim().is_empty()
                        || payload.tournament_type.trim().is_empty()
                        || payload.player_types.len() < 2
                        || payload.player_types.len() > MAX_RPC_ARGUMENTS
                    {
                        return Err(format!("RPC argument {index} has invalid TournamentOptions name, type or playerTypes"));
                    }
                    if [
                        payload.name.as_str(),
                        payload.tournament_type.as_str(),
                        payload.match_options.name.as_str(),
                        payload.match_options.game_type.as_str(),
                        payload.match_options.deck_type.as_str(),
                        payload.match_options.skill_level.as_str(),
                        payload.match_options.match_time_limit.as_str(),
                        payload.match_options.match_buffer_time.as_str(),
                        payload.match_options.mulligan_type.as_str(),
                    ].iter().any(|value| value.len() > 256)
                        || payload.password.as_ref().is_some_and(|value| value.len() > 256)
                        || payload.player_types.iter().any(|value| value.is_empty() || value.len() > 256)
                        || payload.match_options.password.as_ref().is_some_and(|value| value.len() > 256)
                        || payload.match_options.game_type.is_empty()
                        || payload.match_options.deck_type.is_empty()
                        || payload.match_options.skill_level.is_empty()
                        || payload.match_options.match_time_limit.is_empty()
                        || payload.match_options.match_buffer_time.is_empty()
                        || payload.match_options.mulligan_type.is_empty()
                        || payload.match_options.player_types.len() < 2
                        || payload.match_options.player_types.len() > MAX_RPC_ARGUMENTS
                        || payload.match_options.player_types.iter().any(|value| value.is_empty() || value.len() > 256)
                    {
                        return Err(format!("RPC argument {index} TournamentOptions string or playerTypes field exceeds its limit"));
                    }
                    if payload.limited_options.as_ref().is_some_and(|limited| {
                        limited.sets.len() > 64
                            || limited.sets.iter().any(|set| set.is_empty() || set.len() > 16)
                            || limited.draft_cube_name.as_ref().is_some_and(|value| value.len() > 256)
                            || limited.jumpstart_packs.as_ref().is_some_and(|value| value.len() > 256)
                    }) {
                        return Err(format!("RPC argument {index} LimitedOptions exceeds its bounds"));
                    }
                    Ok(RpcArgument::TournamentOptions(Box::new(payload.into())))
                }
                "matchOptions" if exact_fields(&["type", "value"]) => {
                    let value = object
                        .get("value")
                        .cloned()
                        .ok_or_else(|| format!("RPC argument {index} requires object field 'value'"))?;
                    let payload: MatchOptionsArgumentPayload =
                        serde_json::from_value(value).map_err(|error| {
                            format!("RPC argument {index} has an invalid MatchOptions payload: {error}")
                        })?;
                    if payload.name.trim().is_empty()
                        || payload.game_type.is_empty()
                        || payload.deck_type.is_empty()
                        || payload.skill_level.is_empty()
                        || payload.match_time_limit.is_empty()
                        || payload.match_buffer_time.is_empty()
                        || payload.mulligan_type.is_empty()
                        || payload.player_types.len() < 2
                        || payload.player_types.len() > MAX_RPC_ARGUMENTS
                    {
                        return Err(format!("RPC argument {index} has invalid MatchOptions name or playerTypes"));
                    }
                    if [
                        payload.name.as_str(),
                        payload.game_type.as_str(),
                        payload.deck_type.as_str(),
                        payload.skill_level.as_str(),
                        payload.match_time_limit.as_str(),
                        payload.match_buffer_time.as_str(),
                        payload.mulligan_type.as_str(),
                    ].iter().any(|value| value.len() > 256)
                        || payload.password.as_ref().is_some_and(|value| value.len() > 256)
                        || payload.player_types.iter().any(|value| value.is_empty() || value.len() > 256)
                    {
                        return Err(format!("RPC argument {index} MatchOptions string field exceeds its limit"));
                    }
                    Ok(RpcArgument::MatchOptions(Box::new(payload.into())))
                }
                "userData" if exact_fields(&["type", "value"]) => {
                    let payload = object
                        .get("value")
                        .cloned()
                        .ok_or_else(|| format!("RPC argument {index} requires object field 'value'"))?;
                    let payload: UserDataArgumentPayload =
                        serde_json::from_value(payload).map_err(|error| {
                            format!("RPC argument {index} has an invalid UserData payload: {error}")
                        })?;
                    if payload.flag_name.len() > 256 || payload.user_id_str.len() > 256 {
                        return Err(format!("RPC argument {index} UserData string field exceeds 256 bytes"));
                    }
                    Ok(RpcArgument::UserData(Box::new(payload.into())))
                }
                "deckCardLists" if exact_fields(&["type", "name", "author", "cards", "sideboard"]) => {
                    let payload: DeckCardListsArgumentPayload =
                        serde_json::from_value(value.clone()).map_err(|error| {
                            format!("RPC argument {index} has an invalid DeckCardLists payload: {error}")
                        })?;
                    if payload.kind != "deckCardLists" {
                        return Err(format!("RPC argument {index} has an invalid DeckCardLists tag"));
                    }
                    let name = payload.name.trim().to_owned();
                    if name.is_empty() {
                        return Err(format!("RPC argument {index} deck name must not be empty"));
                    }
                    if payload.cards.len() + payload.sideboard.len() > MAX_DECK_CARDS as usize {
                        return Err(format!("RPC argument {index} deck contains too many distinct card entries"));
                    }
                    let cards = payload.cards.into_iter()
                        .map(DeckCardEntry::try_from)
                        .collect::<Result<Vec<_>, _>>()?;
                    let sideboard = payload.sideboard.into_iter()
                        .map(DeckCardEntry::try_from)
                        .collect::<Result<Vec<_>, _>>()?;
                    validate_total_deck_size(&cards, &sideboard)?;
                    Ok(RpcArgument::DeckCardLists {
                        name,
                        author: payload.author.trim().to_owned(),
                        cards,
                        sideboard,
                    })
                }
                "enum" if exact_fields(&["type", "class", "value"]) => {
                    let class_name = object
                        .get("class")
                        .and_then(Value::as_str)
                        .filter(|value| !value.is_empty() && value.len() <= 256)
                        .ok_or_else(|| format!("RPC argument {index} requires non-empty string field 'class'"))?;
                    let constant = string_value()?;
                    if constant.is_empty() || constant.len() > 256 {
                        return Err(format!("RPC argument {index} enum value must contain 1 to 256 UTF-8 bytes"));
                    }
                    Ok(RpcArgument::Enum {
                        class_name: class_name.to_owned(),
                        constant,
                    })
                }
                "null" | "string" | "boolean" | "integer" | "long" | "uuid" | "uuidSet" | "mageVersion" | "deckCardLists" | "userData" | "matchOptions" | "tournamentOptions" | "enum" => {
                    Err(format!("RPC argument {index} has missing, invalid, or unexpected fields for type '{kind}'"))
                }
                _ => Err(format!("RPC argument {index} has unsupported type '{kind}'")),
            }
        })
        .collect()
}

fn parse_mana_type(value: &str) -> Result<ManaType, String> {
    ManaType::from_java_constant(value)
        .ok_or_else(|| format!("unsupported XMage ManaType constant {value:?}"))
}

fn parse_uuid_string(value: &str, name: &str) -> Result<u128, String> {
    let bytes = value.as_bytes();
    let hyphenated = match bytes.len() {
        32 => false,
        36 => true,
        _ => return Err(format!("{name} must be a 32-digit or hyphenated UUID")),
    };

    let mut uuid = 0u128;
    for (index, &byte) in bytes.iter().enumerate() {
        if hyphenated && matches!(index, 8 | 13 | 18 | 23) {
            if byte != b'-' {
                return Err(format!("{name} must be a 32-digit or hyphenated UUID"));
            }
            continue;
        }

        let digit = match byte {
            b'0'..=b'9' => byte - b'0',
            b'a'..=b'f' => byte - b'a' + 10,
            b'A'..=b'F' => byte - b'A' + 10,
            _ => return Err(format!("{name} contains non-hexadecimal UUID characters")),
        };
        uuid = (uuid << 4) | u128::from(digit);
    }

    Ok(uuid)
}

fn attempt_callback_recovery(runtime: &mut SessionRuntime) -> Result<bool, String> {
    match runtime
        .recover_callback_transport_at(std::time::Instant::now())
        .map_err(|error| format!("callback recovery failed: {error}"))?
    {
        xmage_client_core::CallbackRecoveryEvent::Recovered => Ok(true),
        xmage_client_core::CallbackRecoveryEvent::InProgress
        | xmage_client_core::CallbackRecoveryEvent::NotDue { .. }
        | xmage_client_core::CallbackRecoveryEvent::RetryScheduled { .. } => Ok(false),
        xmage_client_core::CallbackRecoveryEvent::ReconnectRequired { error } => Err(format!(
            "callback recovery requires a fresh authenticated session: {error}"
        )),
        xmage_client_core::CallbackRecoveryEvent::TerminalFailure { error } => Err(format!(
            "callback recovery stopped on a terminal failure: {error}"
        )),
        xmage_client_core::CallbackRecoveryEvent::RetriesExhausted { attempts, error } => Err(
            format!("callback recovery exhausted {attempts} retries: {error}"),
        ),
    }
}

fn session_lifecycle_code(lifecycle: xmage_client_core::SessionRuntimeLifecycle) -> u32 {
    use xmage_client_core::SessionRuntimeLifecycle;
    match lifecycle {
        SessionRuntimeLifecycle::Active => 0,
        SessionRuntimeLifecycle::CallbackNeedsRecovery => 1,
        SessionRuntimeLifecycle::ReconnectRequired => 2,
        SessionRuntimeLifecycle::Failed => 3,
        SessionRuntimeLifecycle::ShuttingDown => 4,
        SessionRuntimeLifecycle::Closed => 5,
    }
}

fn terminal_runtime_poll_error(
    poll: &xmage_client_core::SessionRuntimePoll,
) -> Option<String> {
    use xmage_client_core::{LeaseRenewalEvent, SessionRuntimeLifecycle};

    match poll.lifecycle {
        SessionRuntimeLifecycle::ReconnectRequired => match &poll.lease_renewal {
            Some(LeaseRenewalEvent::ReconnectRequired { error }) => {
                Some(format!("session requires reconnection after lease renewal: {error}"))
            }
            _ => Some("session runtime requires reconnection".to_owned()),
        },
        SessionRuntimeLifecycle::Failed => match &poll.lease_renewal {
            Some(LeaseRenewalEvent::TerminalFailure { error }) => {
                Some(format!("session lease renewal failed: {error}"))
            }
            Some(LeaseRenewalEvent::RetriesExhausted { attempts, error }) => Some(format!(
                "session lease renewal exhausted {attempts} retries: {error}"
            )),
            _ => Some("session runtime entered the Failed state".to_owned()),
        },
        _ => None,
    }
}

unsafe fn next_event(handle: *mut XmageSessionHandle) -> Result<Option<XmageOwnedEvent>, String> {
    if handle.is_null() {
        return Err("session handle must not be null".to_owned());
    }
    let handle = unsafe { &*handle };
    let mut state = handle
        .state
        .lock()
        .map_err(|_| "session handle is poisoned".to_owned())?;

    // A failed callback channel is retried by this existing poll owner. While
    // backoff is pending, no second reader is started and queued callbacks remain
    // available to the consumer.
    if state.runtime.lifecycle() == SessionRuntimeLifecycle::CallbackNeedsRecovery
        && !attempt_callback_recovery(&mut state.runtime)?
    {
        return Ok(state.runtime.pop_ready_event().map(owned_event));
    }

    let mut dispatch_backpressure = false;
    if let Some(callback) = state.retry_callback.take() {
        match state.runtime.retry_callback(callback) {
            Ok(result)
                if result.disposition
                    == xmage_client_core::CallbackDispatchDisposition::Stale =>
            {
                let message = "a callback retained for retry became stale before dispatch; the XMage callback sequence is incomplete and requires a fresh session".to_owned();
                state.runtime.mark_failed();
                return Err(message);
            }
            Ok(_) => {}
            Err(error) if error.kind.is_recoverable_backpressure() => {
                state.retry_callback = Some(*error.callback);
                dispatch_backpressure = true;
            }
            Err(error) => {
                let message = format!(
                    "callback cannot be restored within the configured ordering limits; a fresh XMage session is required: {error}"
                );
                state.runtime.mark_failed();
                return Err(message);
            }
        }
    }

    if dispatch_backpressure {
        let retained_message_id = state
            .retry_callback
            .as_ref()
            .expect("dispatch backpressure must retain its rejected callback")
            .envelope
            .message_id();
        match state
            .runtime
            .poll_maintenance_with_retained_callback(retained_message_id)
        {
            Ok(poll) => {
                if let Some(error) = terminal_runtime_poll_error(&poll) {
                    return Err(error);
                }
            }
            Err(_)
                if state.runtime.lifecycle() == SessionRuntimeLifecycle::CallbackNeedsRecovery =>
            {
                // Maintenance-only polling can lose the action-2 channel too.
                // Keep the recovery state machine active instead of terminating
                // the event task while it drains a retained callback.
                let _ = attempt_callback_recovery(&mut state.runtime)?;
            }
            Err(error) => return Err(format!("session maintenance failed: {error}")),
        }
    } else {
        match state.runtime.poll() {
            Ok(poll) => {
                if let Some(error) = terminal_runtime_poll_error(&poll) {
                    return Err(error);
                }
            }
            Err(SessionRuntimeError::CallbackTransport(CallbackTransportError::CallbackPoll(
                CallbackPollError::Dispatch(error),
            ))) if error.kind.is_recoverable_backpressure() => {
                state.retry_callback = Some(*error.callback);
            }
            Err(SessionRuntimeError::CallbackTransport(CallbackTransportError::CallbackPoll(
                CallbackPollError::Dispatch(error),
            ))) => {
                let message = format!(
                    "callback cannot be dispatched within the configured ordering limits; a fresh XMage session is required: {error}"
                );
                state.runtime.mark_failed();
                return Err(message);
            }
            Err(_)
                if state.runtime.lifecycle() == SessionRuntimeLifecycle::CallbackNeedsRecovery =>
            {
                // The initial failure has transitioned the runtime into recovery.
                // Attempt immediately once; subsequent attempts are backoff-driven.
                let _ = attempt_callback_recovery(&mut state.runtime)?;
            }
            Err(error) => return Err(format!("session poll failed: {error}")),
        }
    }

    Ok(state.runtime.pop_ready_event().map(owned_event))
}

fn event_kind_name(kind: ClientEventKind) -> &'static str {
    match kind {
        ClientEventKind::Message(kind) => match kind {
            xmage_client_core::MessageEventKind::Chat => "message.chat",
            xmage_client_core::MessageEventKind::UserMessage => "message.user_message",
            xmage_client_core::MessageEventKind::ServerMessage => "message.server_message",
            xmage_client_core::MessageEventKind::PersonalGameInformation => {
                "message.personal_game_information"
            }
            xmage_client_core::MessageEventKind::GameError => "message.game_error",
            xmage_client_core::MessageEventKind::ViewLimitedDeck => "message.view_limited_deck",
            xmage_client_core::MessageEventKind::ViewSideboard => "message.view_sideboard",
        },
        ClientEventKind::TableChange(kind) => match kind {
            xmage_client_core::TableChangeEventKind::JoinedTable => "table.joined",
            xmage_client_core::TableChangeEventKind::StartTournament => "table.start_tournament",
            xmage_client_core::TableChangeEventKind::TournamentInit => "table.tournament_init",
            xmage_client_core::TableChangeEventKind::TournamentOver => "table.tournament_over",
            xmage_client_core::TableChangeEventKind::StartDraft => "table.start_draft",
            xmage_client_core::TableChangeEventKind::Sideboard => "table.sideboard",
            xmage_client_core::TableChangeEventKind::Construct => "table.construct",
            xmage_client_core::TableChangeEventKind::DraftOver => "table.draft_over",
            xmage_client_core::TableChangeEventKind::DraftInit => "table.draft_init",
            xmage_client_core::TableChangeEventKind::DraftPick => "table.draft_pick",
            xmage_client_core::TableChangeEventKind::ShowTournament => "table.show_tournament",
            xmage_client_core::TableChangeEventKind::WatchGame => "table.watch_game",
            xmage_client_core::TableChangeEventKind::StartGame => "table.start_game",
            xmage_client_core::TableChangeEventKind::GameInit => "table.game_init",
            xmage_client_core::TableChangeEventKind::GameOver => "table.game_over",
            xmage_client_core::TableChangeEventKind::EndGameInfo => "table.end_game_info",
            xmage_client_core::TableChangeEventKind::ReplayGame => "table.replay_game",
            xmage_client_core::TableChangeEventKind::ReplayInit => "table.replay_init",
            xmage_client_core::TableChangeEventKind::ReplayDone => "table.replay_done",
        },
        ClientEventKind::Update(kind) => match kind {
            xmage_client_core::UpdateEventKind::Tournament => "update.tournament",
            xmage_client_core::UpdateEventKind::Draft => "update.draft",
            xmage_client_core::UpdateEventKind::GameSnapshot => "update.game_snapshot",
            xmage_client_core::UpdateEventKind::GameSnapshotWithInform => {
                "update.game_snapshot_with_inform"
            }
            xmage_client_core::UpdateEventKind::ReplaySnapshot => "update.replay_snapshot",
        },
        ClientEventKind::Prompt(kind) => match kind {
            xmage_client_core::PromptEventKind::UserRequest => "prompt.user_request",
            xmage_client_core::PromptEventKind::Target => "prompt.target",
            xmage_client_core::PromptEventKind::ChooseAbility => "prompt.choose_ability",
            xmage_client_core::PromptEventKind::ChoosePile => "prompt.choose_pile",
            xmage_client_core::PromptEventKind::ChooseChoice => "prompt.choose_choice",
            xmage_client_core::PromptEventKind::Ask => "prompt.ask",
            xmage_client_core::PromptEventKind::Select => "prompt.select",
            xmage_client_core::PromptEventKind::PlayMana => "prompt.play_mana",
            xmage_client_core::PromptEventKind::PlayXMana => "prompt.play_x_mana",
            xmage_client_core::PromptEventKind::GetAmount => "prompt.get_amount",
            xmage_client_core::PromptEventKind::GetMultiAmount => "prompt.get_multi_amount",
        },
        ClientEventKind::ClientLocal(kind) => match kind {
            xmage_client_core::ClientLocalEventKind::RedrawGameGui => {
                "client_local.redraw_game_gui"
            }
        },
        ClientEventKind::KnownUnprojected(_) => "known_unprojected",
        ClientEventKind::Unknown => "unknown",
    }
}

fn optional_c_string(value: Option<String>) -> *mut c_char {
    match value {
        Some(value) => CString::new(value)
            .map(CString::into_raw)
            .unwrap_or(ptr::null_mut()),
        None => ptr::null_mut(),
    }
}

fn owned_event(event: ClientEvent) -> XmageOwnedEvent {
    let envelope = event.envelope();
    let payload = payload_json(event.payload(), &event.callback().payload_graph);
    let payload_json = CString::new(payload.to_string()).unwrap_or_default();
    let method_name = CString::new(envelope.method_name()).unwrap_or_default();
    let event_kind = CString::new(event_kind_name(event.kind())).unwrap_or_default();
    let object_id = envelope.object_id().map(|uuid| uuid.to_string());
    let raw_wire = envelope
        .raw_serialized_callback()
        .to_vec()
        .into_boxed_slice();
    let raw_wire_length = raw_wire.len();
    let raw_wire_bytes = Box::into_raw(raw_wire) as *mut u8;

    XmageOwnedEvent {
        message_id: event.message_id(),
        method_name: method_name.into_raw(),
        event_kind: event_kind.into_raw(),
        object_id: optional_c_string(object_id),
        payload_json: payload_json.into_raw(),
        raw_wire_bytes,
        raw_wire_length,
    }
}

fn payload_json(payload: &TypedCallbackPayload, graph: &ObjectGraph) -> Value {
    match payload {
        TypedCallbackPayload::None => json!({ "type": "none" }),
        TypedCallbackPayload::Text(text) => json!({ "type": "text", "value": text }),
        TypedCallbackPayload::TextList(values) => json!({ "type": "text_list", "values": values }),
        TypedCallbackPayload::ChatMessage(view) => chat_json(view),
        TypedCallbackPayload::TableMessage(view) => table_json(view),
        TypedCallbackPayload::DraftMessage(view) => draft_json(view),
        TypedCallbackPayload::TournamentView(view) => tournament_callback_json(view),
        TypedCallbackPayload::GameSnapshot(view) => game_snapshot_json(view),
        TypedCallbackPayload::GameMessage(view) => game_message_json(view),
        TypedCallbackPayload::UserRequest(view) => user_request_json(view),
        TypedCallbackPayload::AbilityPicker(view) => ability_picker_json(view),
        TypedCallbackPayload::GameEnd(view) => game_end_json(view),
        TypedCallbackPayload::Opaque { class_name, node } => json!({
            "type": "opaque",
            "class_name": class_name,
            "value": project_graph_node(graph, *node),
        }),
    }
}

fn node_id(value: Option<xmage_client_core::java_serialization::NodeId>) -> Option<String> {
    value.map(|node| format!("{node:?}"))
}

fn chat_json(view: &ChatMessageView) -> Value {
    json!({
        "type": "chat_message",
        "username": view.username,
        "message": view.message,
        "turn_info": view.turn_info,
        "message_type": view.message_type,
        "color": view.color,
        "sound_to_play": view.sound_to_play,
        "time_node": node_id(view.time),
    })
}

fn table_json(view: &TableClientMessageView) -> Value {
    json!({
        "type": "table_message",
        "flag": view.flag,
        "time": view.time,
        "current_table_id_node": node_id(view.current_table_id),
        "deck_node": node_id(view.deck),
        "deck": view.deck_typed.as_ref().map(deck_view_json),
        "game_id_node": node_id(view.game_id),
        "parent_table_id_node": node_id(view.parent_table_id),
        "player_id_node": node_id(view.player_id),
        "room_id_node": node_id(view.room_id),
    })
}

fn deck_view_json(view: &xmage_client_core::DeckViewProjection) -> Value {
    json!({
        "name": view.name,
        "cards_node": node_id(view.cards_node),
        "cards": view.cards.as_ref().map(simple_cards_json),
        "sideboard_node": node_id(view.sideboard_node),
        "sideboard": view.sideboard.as_ref().map(simple_cards_json),
    })
}

fn simple_card_json(view: &xmage_client_core::SimpleCardViewProjection) -> Value {
    json!({
        "game_object": view.game_object,
        "is_choosable": view.is_choosable,
        "is_selected": view.is_selected,
        "uses_various_art": view.uses_various_art,
        "card_number": view.card_number,
        "expansion_set_code": view.expansion_set_code,
        "id_node": node_id(view.id),
        "id": view.id_uuid,
        "playable_stats_node": node_id(view.playable_stats),
        "playable_stats": view.playable_stats_typed.as_ref().map(playable_object_stats_json),
    })
}

fn simple_cards_json(view: &xmage_client_core::SimpleCardsViewProjection) -> Value {
    json!({
        "entries": view.entries.iter().map(|entry| json!({
            "key_node": node_id(entry.key_node),
            "key_uuid": entry.key_uuid,
            "card_node": node_id(entry.card_node),
            "card": entry.card.as_ref().map(simple_card_json),
        })).collect::<Vec<_>>(),
    })
}

fn draft_pick_suggest_json(view: &xmage_client_core::DraftPickSuggestView) -> Value {
    json!({
        "rank": view.rank,
        "card_id_node": node_id(view.card_id),
        "card_id": view.card_id_uuid,
        "info": view.info,
        "source": view.source,
    })
}

fn draft_pick_view_json(view: &DraftPickView) -> Value {
    json!({
        "picking": view.picking,
        "timeout": view.timeout,
        "booster_node": node_id(view.booster),
        "booster": view.booster_typed.as_ref().map(simple_cards_json),
        "pick_suggests_node": node_id(view.pick_suggests),
        "pick_suggests": view.pick_suggests_typed.as_ref().map(|items| {
            items.iter()
                .map(|item| item.as_ref().map(draft_pick_suggest_json))
                .collect::<Vec<_>>()
        }),
        "picks_node": node_id(view.picks),
        "picks": view.picks_typed.as_ref().map(simple_cards_json),
    })
}

fn draft_json(view: &DraftClientMessageView) -> Value {
    json!({
        "type": "draft_message",
        "draft_view_node": node_id(view.draft_view),
        "draft_pick_view_node": node_id(view.draft_pick_view),
        "draft_view": view.draft_view_typed.as_ref().map(|draft| json!({
            "booster_num": draft.booster_num,
            "card_num": draft.card_num,
            "is_cube": draft.is_cube,
            "players": draft.players,
            "set_codes": draft.set_codes,
            "set_names": draft.set_names,
        })),
        "draft_pick_view": view.draft_pick_view_typed.as_ref().map(|pick| json!({
            "picking": pick.picking,
            "timeout": pick.timeout,
            "booster_node": node_id(pick.booster),
            "booster": pick.booster_typed.as_ref().map(simple_cards_json),
            "pick_suggests_node": node_id(pick.pick_suggests),
            "pick_suggests": pick.pick_suggests_typed.as_ref().map(|items| items.iter().map(|item| item.as_ref().map(draft_pick_suggest_json)).collect::<Vec<_>>()),
            "picks_node": node_id(pick.picks),
            "picks": pick.picks_typed.as_ref().map(simple_cards_json),
        }))
    })
}

fn game_snapshot_json(view: &GameSnapshotView) -> Value {
    json!({
        "type": "game_snapshot",
        "buffer_time": view.buffer_time,
        "game_cycle": view.game_cycle,
        "priority_time": view.priority_time,
        "rollback_turns_allowed": view.rollback_turns_allowed,
        "special": view.special,
        "total_effects_count": view.total_effects_count,
        "total_errors_count": view.total_errors_count,
        "turn": view.turn,
        "active_player_id_node": node_id(view.active_player_id),
        "active_player_name": view.active_player_name,
        "can_play_objects_node": node_id(view.can_play_objects),
        "can_play_objects": view.can_play_objects_typed.as_ref().map(playable_objects_json),
        "phase": view.phase,
        "priority_player_name": view.priority_player_name,
        "step": view.step,
        "my_player_id_node": node_id(view.my_player_id),
        "players_node": node_id(view.players),
        "player_views": view.player_views.as_ref().map(|players| players.iter().map(|player| player.as_ref().map(player_json)).collect::<Vec<_>>()),
        "combat_node": node_id(view.combat),
        "combat_groups": view.combat_groups.as_ref().map(|items| items.iter().map(|item| item.as_ref().map(combat_group_json)).collect::<Vec<_>>()),
        "companion_node": node_id(view.companion),
        "companion_views": view.companion_views.as_ref().map(|items| items.iter().map(|item| item.as_ref().map(revealed_view_json)).collect::<Vec<_>>()),
        "exiles_node": node_id(view.exiles),
        "exile_views": view.exile_views.as_ref().map(|items| items.iter().map(|item| item.as_ref().map(exile_view_json)).collect::<Vec<_>>()),
        "looked_at_node": node_id(view.looked_at),
        "looked_at_views": view.looked_at_views.as_ref().map(|items| items.iter().map(|item| item.as_ref().map(looked_at_view_json)).collect::<Vec<_>>()),
        "stack_node": node_id(view.stack),
        "stack_cards": view.stack_cards.as_ref().map(cards_view_json),
        "stack": view.stack_cards.as_ref().map(cards_view_json),
        "revealed_node": node_id(view.revealed),
        "revealed_cards": view.revealed_cards.as_ref().map(cards_view_json),
        "revealed_views": view.revealed_views.as_ref().map(|items| items.iter().map(|item| item.as_ref().map(revealed_view_json)).collect::<Vec<_>>()),
        "my_hand_node": node_id(view.my_hand),
        "my_hand": view.my_hand_cards.as_ref().map(cards_view_json),
        "my_helper_emblems_node": node_id(view.my_helper_emblems),
        "my_helper_emblems": view.my_helper_emblems_cards.as_ref().map(cards_view_json),
        "opponent_hands_node": node_id(view.opponent_hands),
        "opponent_hands": view.opponent_hands_typed.as_ref().map(named_simple_cards_map_json),
        "watched_hands_node": node_id(view.watched_hands),
        "watched_hands": view.watched_hands_typed.as_ref().map(named_simple_cards_map_json),
    })
}

fn cards_view_json(view: &xmage_client_core::CardsViewProjection) -> Value {
    json!({
        "entries": view.entries.iter().map(|entry| json!({
            "key_node": node_id(entry.key_node),
            "key_uuid": entry.key_uuid,
            "card_node": node_id(entry.card_node),
            "card": entry.card.as_ref().map(card_json),
        })).collect::<Vec<_>>(),
    })
}

fn combat_group_json(view: &xmage_client_core::CombatGroupView) -> Value {
    json!({
        "is_blocked": view.is_blocked,
        "attackers_node": node_id(view.attackers),
        "attackers": view.attackers_cards.as_ref().map(cards_view_json),
        "blockers_node": node_id(view.blockers),
        "blockers": view.blockers_cards.as_ref().map(cards_view_json),
        "defender_id_node": node_id(view.defender_id),
        "defender_id": view.defender_id_uuid,
        "defender_name": view.defender_name,
    })
}

fn revealed_view_json(view: &xmage_client_core::RevealedView) -> Value {
    json!({
        "name": view.name,
        "cards_node": node_id(view.cards),
        "cards": view.cards_view.as_ref().map(cards_view_json),
    })
}

fn exile_view_json(view: &xmage_client_core::ExileView) -> Value {
    json!({
        "id_node": node_id(view.id),
        "id": view.id_uuid,
        "name": view.name,
        "cards": view.cards_view.as_ref().map(cards_view_json),
    })
}

fn looked_at_view_json(view: &xmage_client_core::LookedAtView) -> Value {
    json!({
        "name": view.name,
        "cards_node": node_id(view.cards),
        "cards": view.cards_typed.as_ref().map(simple_cards_json),
    })
}

fn named_simple_cards_map_json(view: &xmage_client_core::NamedSimpleCardsMapProjection) -> Value {
    json!({
        "entries": view.entries.iter().map(|entry| json!({
            "player_name_node": node_id(entry.player_name_node),
            "player_name": entry.player_name,
            "cards_node": node_id(entry.cards_node),
            "cards": entry.cards.as_ref().map(simple_cards_json),
        })).collect::<Vec<_>>(),
    })
}

fn playable_object_record_json(view: &xmage_client_core::PlayableObjectRecordView) -> Value {
    json!({
        "id_node": node_id(view.id),
        "id": view.id_uuid,
        "value": view.value,
    })
}

fn playable_object_stats_json(view: &xmage_client_core::PlayableObjectStatsProjection) -> Value {
    json!({
        "basic_cast_abilities": view.basic_cast_abilities.as_ref().map(|items| items.iter().map(|item| item.as_ref().map(playable_object_record_json)).collect::<Vec<_>>()),
        "basic_mana_abilities": view.basic_mana_abilities.as_ref().map(|items| items.iter().map(|item| item.as_ref().map(playable_object_record_json)).collect::<Vec<_>>()),
        "basic_play_abilities": view.basic_play_abilities.as_ref().map(|items| items.iter().map(|item| item.as_ref().map(playable_object_record_json)).collect::<Vec<_>>()),
        "other": view.other.as_ref().map(|items| items.iter().map(|item| item.as_ref().map(playable_object_record_json)).collect::<Vec<_>>()),
    })
}

fn playable_objects_json(view: &xmage_client_core::PlayableObjectsProjection) -> Value {
    json!({
        "entries": view.entries.iter().map(|entry| json!({
            "key_node": node_id(entry.key_node),
            "key_uuid": entry.key_uuid,
            "stats_node": node_id(entry.stats_node),
            "stats": entry.stats.as_ref().map(playable_object_stats_json),
        })).collect::<Vec<_>>(),
    })
}

fn card_map_entry_json(view: &xmage_client_core::CardMapEntryView) -> Value {
    json!({
        "key_node": node_id(view.key_node),
        "key_uuid": view.key_uuid,
        "card_node": node_id(view.card_node),
        "card": view.card.as_ref().map(card_json),
    })
}

fn command_object_json(view: &xmage_client_core::events::CommandObjectProjection) -> Value {
    json!({
        "node": node_id(Some(view.node)),
        "class_name": view.class_name,
        "id_node": node_id(view.id),
        "id": view.id_uuid,
        "name": view.name,
        "expansion_set_code": view.expansion_set_code,
        "image_file_name": view.image_file_name,
        "image_number": view.image_number,
        "card_number": view.card_number,
        "uses_various_art": view.uses_various_art,
        "rules_node": node_id(view.rules_node),
        "rules": view.rules,
        "playable_stats_node": node_id(view.playable_stats_node),
        "playable_stats": view.playable_stats.as_ref().map(playable_object_stats_json),
        "card_view": view.card_view.as_ref().map(card_json),
    })
}

fn player_json(view: &PlayerView) -> Value {
    let mut value = json!({
        "name": view.name,
        "buffer_time_left": view.buffer_time_left,
        "controlled": view.controlled,
        "hand_count": view.hand_count,
        "has_left": view.has_left,
        "has_priority": view.has_priority,
        "initiative": view.initiative,
        "is_active": view.is_active,
        "is_human": view.is_human,
        "library_count": view.library_count,
        "life": view.life,
        "monarch": view.monarch,
        "passed_all_turns": view.passed_all_turns,
        "passed_turn": view.passed_turn,
        "passed_until_end_of_turn": view.passed_until_end_of_turn,
        "passed_until_end_step_before_my_turn": view.passed_until_end_step_before_my_turn,
        "passed_until_next_main": view.passed_until_next_main,
        "passed_until_stack_resolved": view.passed_until_stack_resolved,
        "priority_time_left_secs": view.priority_time_left_secs,
        "priority_time_saved_time_ms": view.priority_time_saved_time_ms,
        "states_saved_size": view.states_saved_size,
        "wins": view.wins,
        "wins_needed": view.wins_needed,
        "timer_active": view.timer_active,
    });
    merge_json_object(&mut value, json!({
        "player_id_node": node_id(view.player_id),
        "player_id": view.player_id_uuid,
        "attachments_node": node_id(view.attachments),
        "attachments": view.attachments_uuids,
        "battlefield_node": node_id(view.battlefield),
        "battlefield_cards": view.battlefield_cards.as_ref().map(cards_view_json),
        "battlefield_permanents": view.battlefield_permanents.as_ref().map(|items| {
            items.iter().map(card_map_entry_json).collect::<Vec<_>>()
        }),
        "command_list_node": node_id(view.command_list),
        "command_list": view.command_list_objects.as_ref().map(|items| json!({"entries": items.iter().map(|item| item.as_ref().map(command_object_json)).collect::<Vec<_>>()})),
        "command_list_objects": view.command_list_objects.as_ref().map(|items| {
            items.iter().map(|item| item.as_ref().map(command_object_json)).collect::<Vec<_>>()
        }),
        "counters_node": node_id(view.counters),
        "counters": view.counters_typed.as_ref().map(|items| {
            items.iter().map(|item| item.as_ref().map(counter_json)).collect::<Vec<_>>()
        }),
        "designation_names_node": node_id(view.designation_names),
        "designation_names": view.designation_names_typed,
    }));
    merge_json_object(&mut value, json!({
        "exile_node": node_id(view.exile),
        "exile": view.exile_cards.as_ref().map(cards_view_json),
        "exile_cards": view.exile_cards.as_ref().map(cards_view_json),
        "graveyard_node": node_id(view.graveyard),
        "graveyard": view.graveyard_cards.as_ref().map(cards_view_json),
        "graveyard_cards": view.graveyard_cards.as_ref().map(cards_view_json),
        "helper_cards_node": node_id(view.helper_cards),
        "helper_cards": view.helper_cards_view.as_ref().map(cards_view_json),
        "mana_pool_node": node_id(view.mana_pool),
        "mana_pool": view.mana_pool_typed.as_ref().map(mana_pool_json),
        "sideboard_node": node_id(view.sideboard),
        "sideboard_cards": view.sideboard_cards.as_ref().map(cards_view_json),
        "top_card_node": node_id(view.top_card),
        "top_card": view.top_card_typed.as_ref().map(card_json),
        "user_data_node": node_id(view.user_data),
        "user_data": view.user_data_typed.as_ref().map(user_data_json),
    }));
    value
}

fn counter_json(view: &xmage_client_core::CounterView) -> Value {
    json!({ "count": view.count, "name": view.name })
}

fn mana_pool_json(view: &xmage_client_core::ManaPoolView) -> Value {
    json!({
        "black": view.black,
        "blue": view.blue,
        "colorless": view.colorless,
        "green": view.green,
        "red": view.red,
        "white": view.white,
    })
}

fn match_view_list_json(matches: Option<&[Option<MatchViewProjection>]>) -> Value {
    matches
        .map(|matches| Value::Array(
            matches.iter()
                .map(|view| view.as_ref().map(match_view_json).unwrap_or(Value::Null))
                .collect(),
        ))
        .unwrap_or(Value::Null)
}

fn room_user_json(user: &RoomUserSummary) -> Value {
    json!({
        "constructed_rating": user.constructed_rating,
        "general_rating": user.general_rating,
        "limited_rating": user.limited_rating,
        "match_quit_ratio": user.match_quit_ratio,
        "tourney_quit_ratio": user.tourney_quit_ratio,
        "flag_name": user.flag_name,
        "info_games": user.info_games,
        "info_ping": user.info_ping,
        "match_history": user.match_history,
        "tourney_history": user.tourney_history,
        "user_name": user.user_name,
    })
}

fn room_users_json(room: &RoomUsersSummary) -> Value {
    json!({
        "number_active_games": room.number_active_games,
        "number_game_threads": room.number_game_threads,
        "number_max_games": room.number_max_games,
        "users_view_node": node_id(room.users_view_node),
        "users": room.users.as_ref().map(|users| users.iter()
            .map(|user| user.as_ref().map(room_user_json))
            .collect::<Vec<_>>()),
    })
}

fn room_users_list_json(rooms: Option<&[Option<RoomUsersSummary>]>) -> Value {
    rooms
        .map(|rooms| Value::Array(
            rooms.iter()
                .map(|room| room.as_ref().map(room_users_json).unwrap_or(Value::Null))
                .collect(),
        ))
        .unwrap_or(Value::Null)
}

fn tournament_game_json(game: &TournamentGameSummary) -> Value {
    json!({
        "round_num": game.round_num,
        "game_id": game.game_id,
        "game_id_node": node_id(game.game_id_node),
        "match_id": game.match_id,
        "match_id_node": node_id(game.match_id_node),
        "players": game.players,
        "result": game.result,
        "state": game.state,
        "table_id": game.table_id,
        "table_id_node": node_id(game.table_id_node),
    })
}

fn tournament_round_json(round: &TournamentRoundSummary) -> Value {
    json!({
        "games_node": node_id(round.games_node),
        "games": round.games.as_ref().map(|games| games.iter()
            .map(|game| game.as_ref().map(tournament_game_json))
            .collect::<Vec<_>>()),
    })
}

fn tournament_player_json(player: &TournamentPlayerSummary) -> Value {
    json!({
        "points": player.points,
        "quit": player.quit,
        "flag_name": player.flag_name,
        "history": player.history,
        "name": player.name,
        "results": player.results,
        "state": player.state,
    })
}

fn tournament_callback_json(view: &TournamentViewSummary) -> Value {
    let mut value = tournament_view_json(view);
    if let Value::Object(fields) = &mut value {
        fields.insert("type".into(), Value::String("tournament_view".into()));
    }
    value
}

fn tournament_view_json(view: &TournamentViewSummary) -> Value {
    json!({
        "construction_time": view.construction_time,
        "watching_allowed": view.watching_allowed,
        "end_time_node": node_id(view.end_time_node),
        "players_node": node_id(view.players_node),
        "players": view.players.as_ref().map(|players| players.iter()
            .map(|player| player.as_ref().map(tournament_player_json))
            .collect::<Vec<_>>()),
        "rounds_node": node_id(view.rounds_node),
        "rounds": view.rounds.as_ref().map(|rounds| rounds.iter()
            .map(|round| round.as_ref().map(tournament_round_json))
            .collect::<Vec<_>>()),
        "running_info": view.running_info,
        "server_time_node": node_id(view.server_time_node),
        "start_time_node": node_id(view.start_time_node),
        "step_start_time_node": node_id(view.step_start_time_node),
        "tournament_name": view.tournament_name,
        "tournament_state": view.tournament_state,
        "tournament_type": view.tournament_type,
    })
}

fn user_data_json(view: &xmage_client_core::UserDataProjection) -> Value {
    json!({
        "allow_request_show_hand_cards": view.allow_request_show_hand_cards,
        "ask_move_to_grave_order": view.ask_move_to_grave_order,
        "auto_order_trigger": view.auto_order_trigger,
        "auto_target_level": view.auto_target_level,
        "avatar_id": view.avatar_id,
        "confirm_empty_mana_pool": view.confirm_empty_mana_pool,
        "constructed_rating": view.constructed_rating,
        "general_rating": view.general_rating,
        "group_id": view.group_id,
        "limited_rating": view.limited_rating,
        "match_quit_ratio": view.match_quit_ratio,
        "tourney_quit_ratio": view.tourney_quit_ratio,
        "flag_name": view.flag_name,
        "match_history": view.match_history,
        "requested_hand_players_node": node_id(view.requested_hand_players),
        "requested_hand_players": view.requested_hand_players_typed.as_ref().map(|items| items.iter().map(|item| {
            json!({
                "player_id": item.player_id,
                "player_id_node": node_id(item.player_id_node),
                "requested_player_ids": item.requested_player_ids,
                "requested_player_ids_node": node_id(item.requested_player_ids_node),
            })
        }).collect::<Vec<_>>()),
        "tourney_history": view.tourney_history,
        "user_id_str": view.user_id_str,
        "mana_pool_automatic": view.mana_pool_automatic,
        "mana_pool_automatic_restricted": view.mana_pool_automatic_restricted,
        "pass_priority_activation": view.pass_priority_activation,
        "pass_priority_cast": view.pass_priority_cast,
        "use_first_mana_ability": view.use_first_mana_ability,
        "use_same_settings_for_replacement_effects": view.use_same_settings_for_replacement_effects,
        "user_skip_priority_steps_node": node_id(view.user_skip_priority_steps),
        "user_skip_priority_steps": view.user_skip_priority_steps_typed.as_ref().map(user_skip_priority_steps_json),
    })
}

fn skip_priority_steps_json(view: &xmage_client_core::SkipPriorityStepsProjection) -> Value {
    json!({
        "before_combat": view.before_combat,
        "draw": view.draw,
        "end_of_combat": view.end_of_combat,
        "end_of_turn": view.end_of_turn,
        "main1": view.main1,
        "main2": view.main2,
        "upkeep": view.upkeep,
    })
}

fn user_skip_priority_steps_json(
    view: &xmage_client_core::UserSkipPriorityStepsProjection,
) -> Value {
    json!({
        "stop_on_all_end_phases": view.stop_on_all_end_phases,
        "stop_on_all_main_phases": view.stop_on_all_main_phases,
        "stop_on_declare_attackers": view.stop_on_declare_attackers,
        "stop_on_declare_blockers_with_any_permanents": view.stop_on_declare_blockers_with_any_permanents,
        "stop_on_declare_blockers_with_zero_permanents": view.stop_on_declare_blockers_with_zero_permanents,
        "stop_on_stack_new_objects": view.stop_on_stack_new_objects,
        "opponent_turn": view.opponent_turn.as_ref().map(skip_priority_steps_json),
        "your_turn": view.your_turn.as_ref().map(skip_priority_steps_json),
    })
}

fn ability_source_card_json(
    view: &xmage_client_core::events::AbilitySourceCardProjection,
) -> Value {
    json!({
        "node": node_id(Some(view.node)),
        "class_name": view.class_name,
        "id_node": node_id(view.id),
        "id": view.id_uuid,
        "name": view.name,
        "display_name": view.display_name,
        "image_file_name": view.image_file_name,
        "face_down": view.face_down,
    })
}

fn card_json(view: &CardViewProjection) -> Value {
    let mut value = json!({
        "class_name": view.class_name,
        "name": view.name,
        "display_name": view.display_name,
        "display_full_name": view.display_full_name,
        "mana_value": view.mana_value,
        "power": view.power,
        "toughness": view.toughness,
        "loyalty": view.loyalty,
        "defense": view.defense,
        "zone": view.zone,
        "rarity": view.rarity,
        "can_attack": view.can_attack,
        "can_block": view.can_block,
        "is_token": view.is_token,
        "is_ability": view.is_ability,
        "mana_cost_left": view.mana_cost_left,
        "mana_cost_right": view.mana_cost_right,
        "counters": view.counters_typed.as_ref().map(|items| items.iter().map(|item| item.as_ref().map(counter_json)).collect::<Vec<_>>()),
        "card_number": view.card_number,
        "expansion_set_code": view.expansion_set_code,
        "id_node": node_id(view.id),
        "playable_stats_node": node_id(view.playable_stats),
        "playable_stats": view.playable_stats_typed.as_ref().map(playable_object_stats_json),
        "ability_source_card_node": node_id(view.ability_source_card),
        "ability_source_card": view.ability_source_card_typed.as_ref().map(ability_source_card_json),
        "ability_source_name": view.ability_source_name,
        "rules": view.rules,
        "card_types": view.card_types,
        "super_types": view.super_types,
        "permanent": view.permanent.as_ref().map(permanent_json),
    });
    merge_json_object(&mut value, card_flags_json(view));
    merge_json_object(&mut value, card_text_metadata_json(view));
    merge_json_object(&mut value, card_split_metadata_json(view));
    merge_json_object(&mut value, card_uuid_metadata_json(view));
    merge_json_object(&mut value, card_graph_references_json(view));
    merge_json_object(&mut value, card_display_metadata_json(view));
    value
}

fn card_flags_json(view: &CardViewProjection) -> Value {
    json!({
        "game_object": view.game_object,
        "is_choosable": view.is_choosable,
        "is_selected": view.is_selected,
        "uses_various_art": view.uses_various_art,
        "controlled_by_owner": view.controlled_by_owner,
        "extra_deck_card": view.extra_deck_card,
        "face_down": view.face_down,
        "flip_card": view.flip_card,
        "hide_info": view.hide_info,
        "image_number": view.image_number,
        "in_viewer_only": view.in_viewer_only,
        "is_double_faced_card": view.is_double_faced_card,
        "is_split_card": view.is_split_card,
        "original_is_copy": view.original_is_copy,
        "paid": view.paid,
        "rotate": view.rotate,
        "transformable": view.transformable,
        "transformed": view.transformed,
    })
}

fn card_text_metadata_json(view: &CardViewProjection) -> Value {
    json!({
        "alternate_name": view.alternate_name,
        "image_file_name": view.image_file_name,
        "ability_type": view.ability_type,
    })
}

fn merge_json_object(target: &mut Value, source: Value) {
    if let (Some(target), Value::Object(source)) = (target.as_object_mut(), source) {
        target.extend(source);
    }
}

fn card_split_metadata_json(view: &CardViewProjection) -> Value {
    json!({
        "left_split_costs_str": view.left_split_costs_str,
        "left_split_name": view.left_split_name,
        "left_split_rules": view.left_split_rules,
        "left_split_type_line": view.left_split_type_line,
        "mana_cost_left_str": view.mana_cost_left_str,
        "mana_cost_right_str": view.mana_cost_right_str,
        "right_split_costs_str": view.right_split_costs_str,
        "right_split_name": view.right_split_name,
        "right_split_rules": view.right_split_rules,
        "right_split_spell_type": view.right_split_spell_type,
        "right_split_type_line": view.right_split_type_line,
        "starting_defense": view.starting_defense,
        "starting_loyalty": view.starting_loyalty,
    })
}

fn card_uuid_metadata_json(view: &CardViewProjection) -> Value {
    json!({
        "banded_cards_node": node_id(view.banded_cards),
        "banded_card_uuids": view.banded_card_uuids,
        "targets_node": node_id(view.targets),
        "target_uuids": view.target_uuids,
        "paired_card_node": node_id(view.paired_card),
        "paired_card_uuid": view.paired_card_uuid,
        "parent_id_node": node_id(view.parent_id),
        "parent_id_uuid": view.parent_id_uuid,
        "original_color_identity": view.original_color_identity,
    })
}

fn card_graph_references_json(view: &CardViewProjection) -> Value {
    json!({
        "color_node": node_id(view.color),
        "second_card_face_node": node_id(view.second_card_face),
        "ability_node": node_id(view.ability),
        "art_rect_node": node_id(view.art_rect),
        "card_icons_node": node_id(view.card_icons),
        "frame_color_node": node_id(view.frame_color),
        "original_power_node": node_id(view.original_power),
        "original_toughness_node": node_id(view.original_toughness),
        "sub_types_node": node_id(view.sub_types),
        "sub_types": view.sub_types_typed.as_ref().map(|types| json!({
            "is_all_creature_types": types.is_all_creature_types,
            "is_all_nonbasic_land_types": types.is_all_nonbasic_land_types,
        })),
    })
}

fn card_display_metadata_json(view: &CardViewProjection) -> Value {
    json!({
        "counters_node": node_id(view.counters),
        "counters": view.counters_typed.as_ref().map(|items| {
            items
                .iter()
                .map(|item| item.as_ref().map(counter_json))
                .collect::<Vec<_>>()
        }),
        "frame_style": view.frame_style,
        "mage_object_type": view.mage_object_type,
    })
}

fn mutate_view_json(view: &MutateViewProjection) -> Value {
    json!({
        "id_node": node_id(view.id),
        "id": view.id_uuid,
        "name": view.name,
    })
}

fn permanent_json(view: &PermanentViewProjection) -> Value {
    json!({
        "attached_controller_differs": view.attached_controller_differs,
        "attached_to_permanent": view.attached_to_permanent,
        "cloaked": view.cloaked,
        "controlled": view.controlled,
        "copy": view.copy,
        "damage": view.damage,
        "disguised": view.disguised,
        "flipped": view.flipped,
        "manifested": view.manifested,
        "morphed": view.morphed,
        "mutated": view.mutated,
        "tapped": view.tapped,
        "phased_in": view.phased_in,
        "summoning_sickness": view.summoning_sickness,
        "attached_to_node": node_id(view.attached_to),
        "attached_to_uuid": view.attached_to_uuid,
        "attachments_node": node_id(view.attachments),
        "attachment_uuids": view.attachment_uuids,
        "mutate_view_node": node_id(view.mutate_view),
        "mutate_view": view.mutate_view_typed.as_ref().map(mutate_view_json),
        "original_node": node_id(view.original),
        "name_controller": view.name_controller,
        "name_owner": view.name_owner,
    })
}

fn game_message_json(view: &GameClientMessageView) -> Value {
    json!({
        "type": "game_message",
        "flag": view.flag,
        "min": view.min,
        "max": view.max,
        "message": view.message,
        "cards_view1_node": node_id(view.cards_view1),
        "cards_view1": view.cards_view1_typed.as_ref().map(cards_view_json),
        "cards_view2_node": node_id(view.cards_view2),
        "cards_view2": view.cards_view2_typed.as_ref().map(cards_view_json),
        "choice_node": node_id(view.choice),
        "choice_class_name": view.choice_class_name,
        "choice": view.choice_typed.as_ref().map(choice_json),
        "game_view_node": node_id(view.game_view),
        "game_view": view.game_view_typed.as_ref().map(game_snapshot_json),
        "messages_node": node_id(view.messages),
        "multi_amount_messages": view.multi_amount_messages.as_ref().map(|messages| messages.iter().map(|item| item.as_ref().map(multi_amount_json)).collect::<Vec<_>>()),
        "options_node": node_id(view.options),
        "options_entries": view.options_entries.as_ref().map(|entries| {
            entries.iter().map(opaque_map_entry_json).collect::<Vec<_>>()
        }),
        "targets_node": node_id(view.targets),
        "target_value_class_names": view.target_value_class_names,
        "target_ids": view.target_ids,
    })
}

fn choice_json(view: &ChoiceViewProjection) -> Value {
    let mut value = json!({
        "class_name": view.class_name,
        "message": view.message,
        "sub_message": view.sub_message,
        "required": view.required,
        "chosen_normal": view.chosen_normal,
        "chosen_special": view.chosen_special,
        "choices_node": node_id(view.choices_node),
        "key_choices_node": node_id(view.key_choices_node),
        "key_choices": view.key_choices.as_ref().map(|entries| {
            entries.iter().map(opaque_map_entry_json).collect::<Vec<_>>()
        }),
        "search_enabled": view.search_enabled,
        "search_text": view.search_text,
        "hint_type": view.hint_type,
        "special_enabled": view.special_enabled,
        "special_can_be_empty": view.special_can_be_empty,
        "special_text": view.special_text,
        "special_hint": view.special_hint,
        "mana_color_choice": view.mana_color_choice,
        "selected_choice": view.selected_choice,
        "selected_choice_key": view.selected_choice_key,
        "sort_data_node": node_id(view.sort_data_node),
        "sort_data": view.sort_data.as_ref().map(|entries| {
            entries.iter().map(opaque_map_entry_json).collect::<Vec<_>>()
        }),
        "hint_data_node": node_id(view.hint_data_node),
        "hint_data": view.hint_data.as_ref().map(|entries| {
            entries.iter().map(opaque_map_entry_json).collect::<Vec<_>>()
        }),
    });
    merge_json_object(
        &mut value,
        json!({
            "choices": view.choices,
        }),
    );
    value
}

fn opaque_map_entry_json(view: &OpaqueMapEntryView) -> Value {
    json!({
        "key_node": node_id(view.key_node),
        "key_text": view.key_text,
        "value_node": node_id(view.value_node),
        "value_class_name": view.value_class_name,
        "value_string": view.value_string,
        "value_boolean": view.value_boolean,
        "value_integer": view.value_integer,
        "value_strings": view.value_strings,
        "value_uuids": view.value_uuids,
    })
}

fn multi_amount_json(view: &MultiAmountMessageView) -> Value {
    json!({
        "default_value": view.default_value,
        "min": view.min,
        "max": view.max,
        "message": view.message,
    })
}

fn user_request_json(view: &UserRequestMessageView) -> Value {
    json!({
        "type": "user_request",
        "window_size_ratio": view.window_size_ratio,
        "button1_action": view.button1_action,
        "button1_text": view.button1_text,
        "button2_action": view.button2_action,
        "button2_text": view.button2_text,
        "button3_action": view.button3_action,
        "button3_text": view.button3_text,
        "message": view.message,
        "title": view.title,
        "related_user_name": view.related_user_name,
        "game_id": view.game_id_uuid,
        "match_id": view.match_id_uuid,
        "related_user_id": view.related_user_id_uuid,
        "room_id": view.room_id_uuid,
        "table_id": view.table_id_uuid,
        "tournament_id": view.tournament_id_uuid,
    })
}

fn ability_picker_json(view: &AbilityPickerView) -> Value {
    json!({
        "type": "ability_picker",
        "message": view.message,
        "choices_node": node_id(view.choices),
        "choices": view.choices_typed.as_ref().map(|items| items.iter().map(|item| json!({
            "id_node": node_id(item.id_node),
            "id": item.id_uuid,
            "label_node": node_id(item.label_node),
            "label": item.label,
        })).collect::<Vec<_>>()),
        "game_view_node": node_id(view.game_view),
        "game_view": view.game_view_typed.as_ref().map(game_snapshot_json),
    })
}

fn game_end_json(view: &GameEndView) -> Value {
    json!({
        "type": "game_end",
        "loses": view.loses,
        "wins": view.wins,
        "wins_needed": view.wins_needed,
        "won": view.won,
        "additional_info": view.additional_info,
        "game_info": view.game_info,
        "match_info": view.match_info,
        "client_player_node": node_id(view.client_player),
        "client_player": view.client_player_typed.as_ref().map(player_json),
        "match_view_node": node_id(view.match_view),
        "match_view": view.match_view_typed.as_ref().map(match_view_json),
        "players_node": node_id(view.players),
        "players": view.players_typed.as_ref().map(|items| items.iter()
            .map(|item| item.as_ref().map(player_json)).collect::<Vec<_>>()),
        "start_time_node": node_id(view.start_time),
        "end_time_node": node_id(view.end_time),
    })
}

fn match_view_json(view: &MatchViewProjection) -> Value {
    json!({
        "is_tournament": view.is_tournament,
        "rated": view.rated,
        "replay_available": view.replay_available,
        "deck_type": view.deck_type,
        "end_time_node": node_id(view.end_time),
        "game_type": view.game_type,
        "games_node": node_id(view.games),
        "games": view.games_uuids,
        "match_id_node": node_id(view.match_id),
        "match_id": view.match_id_uuid,
        "match_name": view.match_name,
        "players": view.players,
        "result": view.result,
        "start_time_node": node_id(view.start_time),
        "table_id_node": node_id(view.table_id),
        "table_id": view.table_id_uuid,
    })
}

fn resolve_addresses(host: &str, port: u16) -> Result<Vec<SocketAddr>, String> {
    let mut addresses = Vec::new();
    for address in (host, port)
        .to_socket_addrs()
        .map_err(|error| format!("could not resolve {host}:{port}: {error}"))?
    {
        if !addresses.contains(&address) {
            addresses.push(address);
        }
    }
    if addresses.is_empty() {
        return Err(format!("no address resolved for {host}:{port}"));
    }
    Ok(addresses)
}

/// Try every DNS result in order under one shared TCP-connect timeout. A failed
/// address is local to that endpoint; the final error is retained for startup
/// retry classification if all candidates fail.
fn connect_primary_addresses(
    addresses: &[SocketAddr],
    config: &MageServerConnectionConfig,
) -> Result<(SocketAddr, RemotingConnection), (ConnectionError, Vec<SocketAddr>)> {
    let started = Instant::now();
    let mut attempted = Vec::with_capacity(addresses.len());
    let mut last_error = None;

    for address in addresses {
        let remaining = config.connect_timeout.saturating_sub(started.elapsed());
        if remaining.is_zero() {
            break;
        }
        attempted.push(*address);
        match RemotingConnection::connect(
            *address,
            remaining,
            config.io_timeout,
            config.decode_limits,
        ) {
            Ok(connection) => return Ok((*address, connection)),
            Err(error) => last_error = Some(error),
        }
    }

    let error = last_error.unwrap_or_else(|| {
        ConnectionError::Io(std::io::Error::new(
            ErrorKind::TimedOut,
            "primary connection timeout elapsed before an address could be attempted",
        ))
    });
    Err((error, attempted))
}

fn unix_timestamp_ms() -> u128 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis()
}

fn required_string_bounded(
    pointer: *const c_char,
    name: &str,
    max_bytes: usize,
) -> Result<String, String> {
    if pointer.is_null() {
        return Err(format!("{name} must not be null"));
    }
    let value = unsafe { CStr::from_ptr(pointer) };
    if value.to_bytes().len() > max_bytes {
        return Err(format!("{name} exceeds the {max_bytes}-byte limit"));
    }
    value
        .to_str()
        .map(str::to_owned)
        .map_err(|_| format!("{name} must be UTF-8"))
}

fn required_string(pointer: *const c_char, name: &str) -> Result<String, String> {
    if pointer.is_null() {
        return Err(format!("{name} must not be null"));
    }
    let value = unsafe { CStr::from_ptr(pointer) };
    value
        .to_str()
        .map(str::to_owned)
        .map_err(|_| format!("{name} must be UTF-8"))
}

fn optional_string(pointer: *const c_char) -> Result<Option<String>, String> {
    if pointer.is_null() {
        return Ok(None);
    }
    let value = unsafe { CStr::from_ptr(pointer) };
    value
        .to_str()
        .map(|value| Some(value.to_owned()))
        .map_err(|_| "optional session string must be UTF-8".to_owned())
}

fn set_start_error_code(error_code_out: *mut i32, code: i32) {
    if !error_code_out.is_null() {
        unsafe {
            *error_code_out = code;
        }
    }
}

fn is_retryable_primary_connect_error(error: &ConnectionError) -> bool {
    match error {
        ConnectionError::Closed => true,
        ConnectionError::Io(error) => matches!(
            error.kind(),
            ErrorKind::ConnectionRefused
                | ErrorKind::ConnectionReset
                | ErrorKind::ConnectionAborted
                | ErrorKind::NotConnected
                | ErrorKind::AddrNotAvailable
                | ErrorKind::TimedOut
                | ErrorKind::WouldBlock
                | ErrorKind::Interrupted
                | ErrorKind::UnexpectedEof
                | ErrorKind::BrokenPipe
        ),
        ConnectionError::Frame(_)
        | ConnectionError::Serialization(_)
        | ConnectionError::InvalidStreamHeader
        | ConnectionError::MessageTooLarge { .. } => false,
    }
}

fn clear_error(error_out: *mut *mut c_char) {
    if !error_out.is_null() {
        unsafe {
            *error_out = ptr::null_mut();
        }
    }
}

fn set_error(error_out: *mut *mut c_char, message: impl AsRef<str>) {
    if error_out.is_null() {
        return;
    }
    let clean = message.as_ref().replace('\0', "�");
    let value = CString::new(clean).unwrap_or_default();
    unsafe {
        *error_out = value.into_raw();
    }
}

unsafe fn free_c_string(value: *mut c_char) {
    if !value.is_null() {
        drop(unsafe { CString::from_raw(value) });
    }
}


/// Fault-injection helpers are exported only by the manual live-acceptance build.
#[cfg(feature = "live-acceptance-fault-injection")]
fn run_live_acceptance_hook(
    handle: *mut XmageSessionHandle,
    error_out: *mut *mut c_char,
    operation: impl FnOnce(&mut SessionRuntime) -> Result<(), String>,
) -> i32 {
    clear_error(error_out);
    let result = catch_unwind(AssertUnwindSafe(|| {
        if handle.is_null() {
            return Err("session handle must not be null".to_owned());
        }
        let handle = unsafe { &*handle };
        let mut state = handle
            .state
            .lock()
            .map_err(|_| "session handle is poisoned".to_owned())?;
        operation(&mut state.runtime)
    }));
    match result {
        Ok(Ok(())) => 0,
        Ok(Err(error)) => {
            set_error(error_out, error);
            -1
        }
        Err(_) => {
            set_error(error_out, "Rust networking core panicked during live fault injection");
            -1
        }
    }
}

/// Check the server-side MageServer session after callback-channel recovery.
#[cfg(feature = "live-acceptance-fault-injection")]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xmage_session_test_player_session_valid(
    handle: *mut XmageSessionHandle,
    player_session_id: *const c_char,
    valid_out: *mut u8,
    error_out: *mut *mut c_char,
) -> i32 {
    clear_error(error_out);
    if valid_out.is_null() {
        set_error(error_out, "valid_out must not be null");
        return -1;
    }
    let player_session_id = match required_string(player_session_id, "player_session_id") {
        Ok(value) => value,
        Err(error) => {
            set_error(error_out, error);
            return -1;
        }
    };
    let validation = catch_unwind(AssertUnwindSafe(|| {
        if handle.is_null() {
            return Err("session handle must not be null".to_owned());
        }
        let handle = unsafe { &*handle };
        // Queue the ping while the runtime mutex protects its RPC worker state,
        // then release the mutex before waiting for the server response. Callback
        // polling can continue while this diagnostic request is in flight.
        let call = {
            let mut state = handle
                .state
                .lock()
                .map_err(|_| "session handle is poisoned".to_owned())?;
            state
                .runtime
                .queue_player_session_validation_for_live_acceptance(&player_session_id)
                .map_err(|error| error.to_string())?
        };
        let response = call.wait().map_err(|error| error.to_string())?;
        Ok::<bool, String>(response.result_boolean() == Some(true))
    }));
    match validation {
        Ok(Ok(valid)) => {
            unsafe { *valid_out = u8::from(valid) };
            0
        }
        Ok(Err(error)) => {
            set_error(error_out, error);
            -1
        }
        Err(_) => {
            set_error(error_out, "Rust networking core panicked while validating the live player session");
            -1
        }
    }
}

/// Report whether the server has completed the action-4 callback socket handshake.
#[cfg(feature = "live-acceptance-fault-injection")]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xmage_session_test_callback_socket_ready(
    handle: *mut XmageSessionHandle,
    ready_out: *mut u8,
    error_out: *mut *mut c_char,
) -> i32 {
    clear_error(error_out);
    if ready_out.is_null() {
        set_error(error_out, "ready_out must not be null");
        return -1;
    }
    let mut ready = false;
    let status = run_live_acceptance_hook(handle, error_out, |runtime| {
        ready = runtime.callback_transport().has_callback_socket();
        Ok(())
    });
    if status == 0 {
        unsafe { *ready_out = u8::from(ready) };
    }
    status
}

/// Return successful client-originated keepalive writes on the current control socket.
#[cfg(feature = "live-acceptance-fault-injection")]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xmage_session_test_control_ping_count(
    handle: *mut XmageSessionHandle,
    ping_count_out: *mut u64,
    error_out: *mut *mut c_char,
) -> i32 {
    clear_error(error_out);
    if ping_count_out.is_null() {
        set_error(error_out, "ping_count_out must not be null");
        return -1;
    }
    let mut count = 0;
    let status = run_live_acceptance_hook(handle, error_out, |runtime| {
        count = runtime.callback_transport().sent_control_ping_count();
        Ok(())
    });
    if status == 0 {
        unsafe { *ping_count_out = count };
    }
    status
}

/// Abruptly close the current action-2 channel. The next event poll should
/// reconnect the channel and re-register the callback listener over primary RPC.
#[cfg(feature = "live-acceptance-fault-injection")]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xmage_session_test_drop_callback_control(
    handle: *mut XmageSessionHandle,
    error_out: *mut *mut c_char,
) -> i32 {
    run_live_acceptance_hook(handle, error_out, |runtime| {
        runtime.disconnect_callback_control_for_live_acceptance();
        Ok(())
    })
}

/// Abruptly close the primary RPC TCP socket on its owning worker. The next
/// lease renewal must report ReconnectRequired instead of replaying an RPC.
#[cfg(feature = "live-acceptance-fault-injection")]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xmage_session_test_drop_primary_connection(
    handle: *mut XmageSessionHandle,
    error_out: *mut *mut c_char,
) -> i32 {
    run_live_acceptance_hook(handle, error_out, |runtime| {
        runtime
            .disconnect_primary_for_live_acceptance()
            .map_err(|error| error.to_string())
    })
}

/// Return lifecycle codes for live acceptance: 0 active, 1 callback recovery,
/// 2 reconnect required, 3 failed, 4 shutting down, 5 closed.
#[cfg(feature = "live-acceptance-fault-injection")]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xmage_session_test_lifecycle(
    handle: *mut XmageSessionHandle,
    lifecycle_out: *mut u32,
    error_out: *mut *mut c_char,
) -> i32 {
    clear_error(error_out);
    if lifecycle_out.is_null() {
        set_error(error_out, "lifecycle_out must not be null");
        return -1;
    }
    let result = catch_unwind(AssertUnwindSafe(|| {
        if handle.is_null() {
            return Err("session handle must not be null".to_owned());
        }
        let handle = unsafe { &*handle };
        let state = handle
            .state
            .lock()
            .map_err(|_| "session handle is poisoned".to_owned())?;
        Ok(session_lifecycle_code(state.runtime.lifecycle()))
    }));
    match result {
        Ok(Ok(code)) => {
            unsafe { *lifecycle_out = code };
            0
        }
        Ok(Err(error)) => {
            set_error(error_out, error);
            -1
        }
        Err(_) => {
            set_error(error_out, "Rust networking core panicked while reading test lifecycle");
            -1
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use xmage_client_core::{
        DraftPickSuggestView, PlayableObjectRecordView, PlayableObjectStatsProjection,
        SimpleCardMapEntryView, SimpleCardViewProjection, SimpleCardsViewProjection,
    };

    #[test]
    fn table_json_includes_typed_deck_view_and_card_collections() {
        let view = TableClientMessageView {
            deck: Some(xmage_client_core::java_serialization::NodeId(1)),
            deck_typed: Some(xmage_client_core::DeckViewProjection {
                name: Some("Limited test deck".into()),
                cards_node: Some(xmage_client_core::java_serialization::NodeId(2)),
                cards: Some(SimpleCardsViewProjection { entries: vec![] }),
                sideboard_node: Some(xmage_client_core::java_serialization::NodeId(3)),
                sideboard: Some(SimpleCardsViewProjection { entries: vec![] }),
            }),
            ..TableClientMessageView::default()
        };

        let value = table_json(&view);
        assert_eq!(value["deck_node"], "NodeId(1)");
        assert_eq!(value["deck"]["name"], "Limited test deck");
        assert_eq!(value["deck"]["cards_node"], "NodeId(2)");
        assert_eq!(value["deck"]["cards"]["entries"].as_array().unwrap().len(), 0);
        assert_eq!(value["deck"]["sideboard_node"], "NodeId(3)");
        assert_eq!(value["deck"]["sideboard"]["entries"].as_array().unwrap().len(), 0);
    }

    #[test]
    fn permanent_json_includes_typed_mutate_view() {
        let view = PermanentViewProjection {
            attached_to_uuid: Some("aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001".into()),
            mutate_view_typed: Some(MutateViewProjection {
                id: None,
                id_uuid: Some("12345678-9abc-def0-0fed-cba987654321".into()),
                name: Some("Mutated creature".into()),
            }),
            ..PermanentViewProjection::default()
        };

        let value = permanent_json(&view);
        assert_eq!(
            value["mutate_view"]["id"],
            "12345678-9abc-def0-0fed-cba987654321"
        );
        assert_eq!(value["mutate_view"]["name"], "Mutated creature");
        assert!(value["mutate_view_node"].is_null());
        assert_eq!(value["attached_to_uuid"], "aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001");
    }


    #[test]
    fn lobby_tables_json_includes_full_pinned_table_and_seat_metadata() {
        let table = LobbyTableSummary {
            table_id: Some("12345678-9abc-def0-0fed-cba987654321".into()),
            table_id_node: None,
            additional_info_full: Some("Bring a casual deck".into()),
            additional_info_short: Some("Casual".into()),
            games_uuids: Some(vec![Some(
                "77778888-9999-aaaa-bbbb-ccccddddeeee".into(),
            )]),
            minimum_rating: Some("1600".into()),
            quit_ratio: Some("2%".into()),
            seats: vec![Some(xmage_client_core::LobbySeatSummary {
                player_id: Some("aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001".into()),
                player_name: Some("Alice".into()),
                player_type: Some("HUMAN".into()),
                flag_name: Some("CA".into()),
                history: Some("Won 3 of the last 5 matches".into()),
                general_rating: Some(1650),
                ..xmage_client_core::LobbySeatSummary::default()
            })],
            ..LobbyTableSummary::default()
        };

        let value: Value = serde_json::from_str(&lobby_tables_json(&[table]).unwrap()).unwrap();
        let table = &value[0];
        assert_eq!(table["additional_info_full"], "Bring a casual deck");
        assert_eq!(table["minimum_rating"], "1600");
        assert_eq!(table["quit_ratio"], "2%");
        assert_eq!(table["games"][0], "77778888-9999-aaaa-bbbb-ccccddddeeee");
        assert_eq!(table["games_node"], Value::Null);
        assert_eq!(table["seats"][0]["history"], "Won 3 of the last 5 matches");
        assert_eq!(table["seats"][0]["player_id"], "aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001");
        assert_eq!(table["seats"][0]["general_rating"], 1650);
    }


    #[test]
    fn draft_pick_view_json_preserves_cards_suggestions_and_node_references() {
        let view = DraftPickView {
            picking: Some(true),
            timeout: Some(15),
            booster: Some(xmage_client_core::java_serialization::NodeId(1)),
            booster_typed: Some(SimpleCardsViewProjection {
                entries: vec![SimpleCardMapEntryView {
                    key_node: Some(xmage_client_core::java_serialization::NodeId(2)),
                    key_uuid: Some("12345678-9abc-def0-0fed-cba987654321".into()),
                    card_node: Some(xmage_client_core::java_serialization::NodeId(3)),
                    card: Some(SimpleCardViewProjection {
                        game_object: Some(false),
                        is_choosable: Some(true),
                        is_selected: Some(false),
                        card_number: Some("013".into()),
                        expansion_set_code: Some("M21".into()),
                        id: Some(xmage_client_core::java_serialization::NodeId(4)),
                        id_uuid: Some("aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001".into()),
                        playable_stats: Some(xmage_client_core::java_serialization::NodeId(13)),
                        playable_stats_typed: Some(PlayableObjectStatsProjection {
                            basic_cast_abilities: Some(vec![Some(PlayableObjectRecordView {
                                id: Some(xmage_client_core::java_serialization::NodeId(12)),
                                id_uuid: Some("bbbbbbbb-cccc-dddd-eeee-ffffffff0001".into()),
                                value: Some("Cast".into()),
                            })]),
                            ..Default::default()
                        }),
                        ..Default::default()
                    }),
                }],
            }),
            pick_suggests: Some(xmage_client_core::java_serialization::NodeId(5)),
            pick_suggests_typed: Some(vec![Some(DraftPickSuggestView {
                rank: Some(1),
                card_id: Some(xmage_client_core::java_serialization::NodeId(6)),
                card_id_uuid: Some("aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001".into()),
                info: Some("Best pick".into()),
                source: Some("ranker".into()),
            })]),
            picks: Some(xmage_client_core::java_serialization::NodeId(7)),
            picks_typed: Some(SimpleCardsViewProjection::default()),
        };
        let json = draft_pick_view_json(&view);
        assert_eq!(json["picking"], true);
        assert_eq!(json["timeout"], 15);
        assert_eq!(json["booster_node"], "NodeId(1)");
        assert_eq!(json["booster"]["entries"][0]["key_uuid"], "12345678-9abc-def0-0fed-cba987654321");
        assert_eq!(json["booster"]["entries"][0]["card"]["card_number"], "013");
        assert_eq!(json["booster"]["entries"][0]["card"]["id_node"], "NodeId(4)");
        assert_eq!(json["booster"]["entries"][0]["card"]["playable_stats_node"], "NodeId(13)");
        assert_eq!(
            json["booster"]["entries"][0]["card"]["playable_stats"]["basic_cast_abilities"][0]["value"],
            "Cast"
        );
        assert_eq!(
            json["booster"]["entries"][0]["card"]["playable_stats"]["basic_cast_abilities"][0]["id_node"],
            "NodeId(12)"
        );
        assert_eq!(json["pick_suggests_node"], "NodeId(5)");
        assert_eq!(json["pick_suggests"][0]["rank"], 1);
        assert_eq!(json["pick_suggests"][0]["card_id"], "aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001");
        assert_eq!(json["picks_node"], "NodeId(7)");
        assert_eq!(json["picks"]["entries"], json!([]));
    }

    #[test]
    fn lobby_table_json_preserves_complete_table_and_seat_fields() {
        let table = LobbyTableSummary {
            table_id: Some("12345678-9abc-def0-0fed-cba987654321".into()),
            table_id_node: Some(xmage_client_core::java_serialization::NodeId(1)),
            table_name: Some("Friday Commander".into()),
            table_state: Some("WAITING".into()),
            table_state_text: Some("Waiting for players".into()),
            game_type: Some("Commander".into()),
            deck_type: Some("Commander".into()),
            controller_name: Some("Alice".into()),
            additional_info_full: Some("Bring a casual deck".into()),
            additional_info_short: Some("Casual".into()),
            create_time: Some(xmage_client_core::java_serialization::NodeId(2)),
            games: Some(xmage_client_core::java_serialization::NodeId(3)),
            games_uuids: Some(vec![Some("aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001".into())]),
            minimum_rating: Some("1600".into()),
            quit_ratio: Some("2%".into()),
            seats_info: Some("1/4".into()),
            skill_level: Some("CASUAL".into()),
            is_tournament: Some(false),
            limited: Some(false),
            passworded: Some(false),
            rated: Some(true),
            spectators_allowed: Some(true),
            seats: vec![Some(xmage_client_core::LobbySeatSummary {
                player_id: Some("11112222-3333-4444-5555-666677778888".into()),
                player_id_node: Some(xmage_client_core::java_serialization::NodeId(4)),
                player_name: Some("Alice".into()),
                player_type: Some("HUMAN".into()),
                flag_name: Some("CA".into()),
                history: Some("Won 3 of the last 5 matches".into()),
                general_rating: Some(1650),
                limited_rating: Some(1550),
                constructed_rating: Some(1700),
            })],
        };
        let json = lobby_table_json(&table);
        assert_eq!(json["table_id"], "12345678-9abc-def0-0fed-cba987654321");
        assert_eq!(json["table_id_node"], "NodeId(1)");
        assert_eq!(json["additional_info_full"], "Bring a casual deck");
        assert_eq!(json["create_time_node"], "NodeId(2)");
        assert_eq!(json["games"][0], "aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001");
        assert_eq!(json["minimum_rating"], "1600");
        assert_eq!(json["quit_ratio"], "2%");
        assert_eq!(json["seats"][0]["player_id"], "11112222-3333-4444-5555-666677778888");
        assert_eq!(json["seats"][0]["history"], "Won 3 of the last 5 matches");
    }

    #[test]
    fn match_view_list_json_preserves_fields_uuid_values_and_nodes() {
        let view = MatchViewProjection {
            is_tournament: Some(false),
            rated: Some(true),
            replay_available: Some(true),
            deck_type: Some("Constructed - Freeform".into()),
            end_time: Some(xmage_client_core::java_serialization::NodeId(1)),
            game_type: Some("Two Player Duel".into()),
            games: Some(xmage_client_core::java_serialization::NodeId(2)),
            games_uuids: Some(vec![Some("aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001".into())]),
            match_id: Some(xmage_client_core::java_serialization::NodeId(3)),
            match_id_uuid: Some("12345678-9abc-def0-0fed-cba987654321".into()),
            match_name: Some("Friday match".into()),
            players: Some("Alice vs Bob".into()),
            result: Some("Alice won".into()),
            start_time: Some(xmage_client_core::java_serialization::NodeId(4)),
            table_id: Some(xmage_client_core::java_serialization::NodeId(5)),
            table_id_uuid: Some("11112222-3333-4444-5555-666677778888".into()),
        };
        let json = match_view_list_json(Some(&[Some(view)]));
        assert_eq!(json[0]["match_name"], "Friday match");
        assert_eq!(json[0]["rated"], true);
        assert_eq!(json[0]["match_id"], "12345678-9abc-def0-0fed-cba987654321");
        assert_eq!(json[0]["match_id_node"], "NodeId(3)");
        assert_eq!(json[0]["table_id"], "11112222-3333-4444-5555-666677778888");
        assert_eq!(json[0]["games"][0], "aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001");
        assert_eq!(match_view_list_json(Some(&[])), json!([]));
        assert_eq!(match_view_list_json(None), Value::Null);
    }

    #[test]
    fn tournament_callback_payload_is_exposed_as_typed_json() {
        let payload = TypedCallbackPayload::TournamentView(Box::new(TournamentViewSummary {
            tournament_name: Some("Friday Draft".into()),
            tournament_state: Some("IN_PROGRESS".into()),
            ..TournamentViewSummary::default()
        }));
        let json = payload_json(
            &payload,
            &xmage_client_core::java_serialization::ObjectGraph::default(),
        );
        assert_eq!(json["type"], "tournament_view");
        assert_eq!(json["tournament_name"], "Friday Draft");
        assert_eq!(json["tournament_state"], "IN_PROGRESS");
    }

    #[test]
    fn tournament_view_json_preserves_nested_players_games_and_source_nodes() {
        let view = TournamentViewSummary {
            construction_time: Some(60),
            watching_allowed: Some(true),
            end_time_node: Some(xmage_client_core::java_serialization::NodeId(1)),
            players_node: Some(xmage_client_core::java_serialization::NodeId(2)),
            players: Some(vec![Some(TournamentPlayerSummary {
                points: Some(9),
                quit: Some(false),
                flag_name: Some("CA".into()),
                history: Some("Won 3 matches".into()),
                name: Some("Alice".into()),
                results: Some("2-0".into()),
                state: Some("ACTIVE".into()),
            })]),
            rounds_node: Some(xmage_client_core::java_serialization::NodeId(3)),
            rounds: Some(vec![Some(TournamentRoundSummary {
                games_node: Some(xmage_client_core::java_serialization::NodeId(4)),
                games: Some(vec![Some(TournamentGameSummary {
                    round_num: Some(2),
                    game_id: Some("12345678-9abc-def0-0fed-cba987654321".into()),
                    game_id_node: Some(xmage_client_core::java_serialization::NodeId(5)),
                    match_id: Some("11112222-3333-4444-5555-666677778888".into()),
                    match_id_node: Some(xmage_client_core::java_serialization::NodeId(6)),
                    players: Some("Alice vs Bob".into()),
                    result: Some("Alice won".into()),
                    state: Some("FINISHED".into()),
                    table_id: Some("aaaabbbb-cccc-dddd-eeee-ffff00001111".into()),
                    table_id_node: Some(xmage_client_core::java_serialization::NodeId(7)),
                })]),
            })]),
            running_info: Some("Round 2".into()),
            server_time_node: Some(xmage_client_core::java_serialization::NodeId(8)),
            start_time_node: Some(xmage_client_core::java_serialization::NodeId(9)),
            step_start_time_node: Some(xmage_client_core::java_serialization::NodeId(10)),
            tournament_name: Some("Friday Draft".into()),
            tournament_state: Some("IN_PROGRESS".into()),
            tournament_type: Some("SWISS".into()),
        };
        let json = tournament_view_json(&view);
        assert_eq!(json["construction_time"], 60);
        assert_eq!(json["watching_allowed"], true);
        assert_eq!(json["end_time_node"], "NodeId(1)");
        assert_eq!(json["players"][0]["name"], "Alice");
        assert_eq!(json["players"][0]["points"], 9);
        assert_eq!(json["rounds_node"], "NodeId(3)");
        assert_eq!(json["rounds"][0]["games_node"], "NodeId(4)");
        assert_eq!(json["rounds"][0]["games"][0]["game_id"], "12345678-9abc-def0-0fed-cba987654321");
        assert_eq!(json["rounds"][0]["games"][0]["game_id_node"], "NodeId(5)");
        assert_eq!(json["rounds"][0]["games"][0]["match_id"], "11112222-3333-4444-5555-666677778888");
        assert_eq!(json["rounds"][0]["games"][0]["table_id"], "aaaabbbb-cccc-dddd-eeee-ffff00001111");
        assert_eq!(json["tournament_name"], "Friday Draft");
        assert_eq!(json["tournament_state"], "IN_PROGRESS");
    }

    #[test]
    fn room_users_json_preserves_stats_and_nested_user_summaries() {
        let view = RoomUsersSummary {
            number_active_games: Some(4),
            number_game_threads: Some(8),
            number_max_games: Some(20),
            users_view_node: Some(xmage_client_core::java_serialization::NodeId(9)),
            users: Some(vec![Some(RoomUserSummary {
                user_name: Some("Alice".into()),
                constructed_rating: Some(1850),
                general_rating: Some(1750),
                limited_rating: Some(1650),
                match_quit_ratio: Some(5),
                tourney_quit_ratio: Some(3),
                flag_name: Some("CA".into()),
                info_games: Some("2 active games".into()),
                info_ping: Some("42 ms".into()),
                match_history: Some("Played 18 matches".into()),
                tourney_history: Some("Joined 3 drafts".into()),
            })]),
        };
        let json = room_users_json(&view);
        assert_eq!(json["number_active_games"], 4);
        assert_eq!(json["number_game_threads"], 8);
        assert_eq!(json["number_max_games"], 20);
        assert_eq!(json["users_view_node"], "NodeId(9)");
        assert_eq!(json["users"][0]["user_name"], "Alice");
        assert_eq!(json["users"][0]["constructed_rating"], 1850);
        assert_eq!(json["users"][0]["info_ping"], "42 ms");
        assert_eq!(json["users"][0]["match_history"], "Played 18 matches");

        assert_eq!(room_users_list_json(Some(&[])), json!([]));
        assert_eq!(room_users_list_json(None), Value::Null);
    }

    #[test]
    fn user_data_json_includes_all_pinned_fields_and_requested_hand_map() {
        let view = xmage_client_core::UserDataProjection {
            constructed_rating: Some(1850),
            general_rating: Some(1750),
            group_id: Some(2),
            limited_rating: Some(1650),
            match_quit_ratio: Some(5),
            tourney_quit_ratio: Some(3),
            match_history: Some("Played 10 matches".into()),
            requested_hand_players_typed: Some(vec![
                xmage_client_core::RequestedHandPlayersEntryView {
                    player_id: Some("11112222-3333-4444-5555-666677778888".into()),
                    requested_player_ids: Some(vec![Some(
                        "aaaabbbb-cccc-dddd-eeee-ffff00001111".into(),
                    )]),
                    ..Default::default()
                },
            ]),
            tourney_history: Some("Joined 4 drafts".into()),
            user_id_str: Some("alice".into()),
            ..Default::default()
        };
        let value = user_data_json(&view);
        assert_eq!(value["constructed_rating"], 1850);
        assert_eq!(value["general_rating"], 1750);
        assert_eq!(value["group_id"], 2);
        assert_eq!(value["limited_rating"], 1650);
        assert_eq!(value["match_quit_ratio"], 5);
        assert_eq!(value["tourney_quit_ratio"], 3);
        assert_eq!(value["match_history"], "Played 10 matches");
        assert_eq!(value["requested_hand_players"][0]["player_id"], "11112222-3333-4444-5555-666677778888");
        assert_eq!(value["requested_hand_players"][0]["requested_player_ids"][0], "aaaabbbb-cccc-dddd-eeee-ffff00001111");
        assert_eq!(value["tourney_history"], "Joined 4 drafts");
        assert_eq!(value["user_id_str"], "alice");
    }

    #[test]
    fn user_request_json_exposes_action_context_as_uuids_without_node_ids() {
        let view = xmage_client_core::UserRequestMessageView {
            game_id_uuid: Some("12345678-90ab-cdef-1234-567890abcdef".into()),
            match_id_uuid: Some("23456789-0abc-def1-2345-67890abcdef1".into()),
            related_user_id_uuid: Some("34567890-abcd-ef12-3456-7890abcdef12".into()),
            room_id_uuid: Some("4567890a-bcde-f123-4567-890abcdef123".into()),
            table_id_uuid: Some("567890ab-cdef-1234-5678-90abcdef1234".into()),
            tournament_id_uuid: Some("67890abc-def1-2345-6789-0abcdef12345".into()),
            button1_action: Some("ADD_PERMISSION_TO_SEE_HAND_CARDS".into()),
            ..xmage_client_core::UserRequestMessageView::default()
        };
        let json = user_request_json(&view);
        assert_eq!(json["game_id"], "12345678-90ab-cdef-1234-567890abcdef");
        assert_eq!(json["related_user_id"], "34567890-abcd-ef12-3456-7890abcdef12");
        assert_eq!(json["room_id"], "4567890a-bcde-f123-4567-890abcdef123");
        assert_eq!(json["table_id"], "567890ab-cdef-1234-5678-90abcdef1234");
        assert_eq!(json["tournament_id"], "67890abc-def1-2345-6789-0abcdef12345");
        assert_eq!(json["button1_action"], "ADD_PERMISSION_TO_SEE_HAND_CARDS");
        for key in ["game_id_node", "match_id_node", "related_user_id_node", "room_id_node", "table_id_node", "tournament_id_node"] {
            assert!(!json.as_object().unwrap().contains_key(key), "unexpected internal field: {key}");
        }
    }

    #[test]
    fn ability_picker_json_includes_typed_game_view_and_original_node() {
        let view = AbilityPickerView {
            game_view: Some(xmage_client_core::java_serialization::NodeId(12)),
            game_view_typed: Some(GameSnapshotView {
                turn: Some(17),
                phase: Some("COMBAT".into()),
                step: Some("DECLARE_ATTACKERS".into()),
                active_player_name: Some("Alice".into()),
                priority_player_name: Some("Bob".into()),
                ..GameSnapshotView::default()
            }),
            message: Some("Choose a mode".into()),
            ..AbilityPickerView::default()
        };

        let payload = ability_picker_json(&view);
        assert_eq!(payload["type"], "ability_picker");
        assert_eq!(payload["message"], "Choose a mode");
        assert_eq!(payload["game_view_node"], "NodeId(12)");
        assert_eq!(payload["game_view"]["type"], "game_snapshot");
        assert_eq!(payload["game_view"]["turn"], 17);
        assert_eq!(payload["game_view"]["phase"], "COMBAT");
        assert_eq!(payload["game_view"]["step"], "DECLARE_ATTACKERS");
        assert_eq!(payload["game_view"]["active_player_name"], "Alice");
        assert_eq!(payload["game_view"]["priority_player_name"], "Bob");
    }

    #[test]
    fn ability_picker_json_includes_typed_game_context_and_node_id() {
        let view = AbilityPickerView {
            choices: Some(xmage_client_core::java_serialization::NodeId(3)),
            choices_typed: None,
            game_view: Some(xmage_client_core::java_serialization::NodeId(12)),
            game_view_typed: Some(GameSnapshotView {
                turn: Some(17),
                phase: Some("COMBAT".into()),
                step: Some("DECLARE_ATTACKERS".into()),
                active_player_name: Some("Alice".into()),
                priority_player_name: Some("Bob".into()),
                ..GameSnapshotView::default()
            }),
            message: Some("Choose a mode".into()),
        };

        let payload = ability_picker_json(&view);
        assert_eq!(payload["type"], "ability_picker");
        assert_eq!(payload["choices_node"], "NodeId(3)");
        assert_eq!(payload["game_view_node"], "NodeId(12)");
        assert_eq!(payload["game_view"]["type"], "game_snapshot");
        assert_eq!(payload["game_view"]["turn"], 17);
        assert_eq!(payload["game_view"]["phase"], "COMBAT");
        assert_eq!(payload["game_view"]["step"], "DECLARE_ATTACKERS");
        assert_eq!(payload["game_view"]["active_player_name"], "Alice");
        assert_eq!(payload["game_view"]["priority_player_name"], "Bob");
    }

    #[test]
    fn game_end_json_includes_nested_match_and_player_summaries() {
        let player = PlayerView {
            name: Some("Alice".into()),
            life: Some(20),
            ..PlayerView::default()
        };
        let view = GameEndView {
            client_player_typed: Some(player.clone()),
            match_view_typed: Some(MatchViewProjection {
                rated: Some(true),
                match_id_uuid: Some("12345678-9abc-def0-0fed-cba987654321".into()),
                match_name: Some("Evening match".into()),
                games_uuids: Some(vec![Some(
                    "aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001".into(),
                )]),
                ..MatchViewProjection::default()
            }),
            players_typed: Some(vec![Some(player), None]),
            ..GameEndView::default()
        };

        let value = game_end_json(&view);
        assert_eq!(value["client_player"]["name"], "Alice");
        assert_eq!(value["client_player"]["life"], 20);
        assert_eq!(value["match_view"]["rated"], true);
        assert_eq!(value["match_view"]["match_name"], "Evening match");
        assert_eq!(
            value["match_view"]["match_id"],
            "12345678-9abc-def0-0fed-cba987654321"
        );
        assert_eq!(
            value["match_view"]["games"][0],
            "aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001"
        );
        assert_eq!(value["players"][0]["name"], "Alice");
        assert!(value["players"][1].is_null());
        assert!(value["client_player_node"].is_null());
    }

    #[test]
    fn session_lifecycle_ffi_codes_are_stable() {
        use xmage_client_core::SessionRuntimeLifecycle;

        assert_eq!(session_lifecycle_code(SessionRuntimeLifecycle::Active), 0);
        assert_eq!(session_lifecycle_code(SessionRuntimeLifecycle::CallbackNeedsRecovery), 1);
        assert_eq!(session_lifecycle_code(SessionRuntimeLifecycle::ReconnectRequired), 2);
        assert_eq!(session_lifecycle_code(SessionRuntimeLifecycle::Failed), 3);
        assert_eq!(session_lifecycle_code(SessionRuntimeLifecycle::ShuttingDown), 4);
        assert_eq!(session_lifecycle_code(SessionRuntimeLifecycle::Closed), 5);
    }

    #[test]
    fn primary_connection_falls_back_to_next_resolved_address() {
        use std::io::{Read, Write};
        use std::thread;

        let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let fallback_address = listener.local_addr().unwrap();
        let rejected_address: SocketAddr = "127.0.0.1:0".parse().unwrap();

        let server = thread::spawn(move || {
            let (mut stream, _) = listener.accept().unwrap();
            let mut header = [0u8; 4];
            stream.read_exact(&mut header).unwrap();
            assert_eq!(header, [0xac, 0xed, 0x00, 0x05]);
            stream.write_all(&header).unwrap();
            stream.flush().unwrap();
        });

        let config = MageServerConnectionConfig::new(rejected_address)
            .with_timeouts(Duration::from_secs(2), Duration::from_secs(2));
        let (selected, connection) =
            connect_primary_addresses(&[rejected_address, fallback_address], &config).unwrap();

        assert_eq!(selected, fallback_address);
        assert_eq!(connection.peer_addr(), Some(fallback_address));
        connection.shutdown();
        server.join().unwrap();
    }

    #[test]
    fn terminal_lease_renewal_failure_is_preserved_for_the_application() {
        let poll = xmage_client_core::SessionRuntimePoll {
            lifecycle: SessionRuntimeLifecycle::Failed,
            lease_renewal: Some(xmage_client_core::LeaseRenewalEvent::TerminalFailure {
                error: "server rejected lease holder".into(),
            }),
            ..Default::default()
        };
        assert_eq!(
            terminal_runtime_poll_error(&poll).as_deref(),
            Some("session lease renewal failed: server rejected lease holder")
        );
    }

    #[test]
    fn exhausted_lease_retries_report_the_attempt_count() {
        let poll = xmage_client_core::SessionRuntimePoll {
            lifecycle: SessionRuntimeLifecycle::Failed,
            lease_renewal: Some(xmage_client_core::LeaseRenewalEvent::RetriesExhausted {
                attempts: 3,
                error: "connection reset".into(),
            }),
            ..Default::default()
        };
        assert_eq!(
            terminal_runtime_poll_error(&poll).as_deref(),
            Some("session lease renewal exhausted 3 retries: connection reset")
        );
    }

    #[test]
    fn transient_lease_retry_does_not_fail_the_event_pump() {
        let poll = xmage_client_core::SessionRuntimePoll {
            lifecycle: SessionRuntimeLifecycle::Active,
            lease_renewal: Some(xmage_client_core::LeaseRenewalEvent::RetryScheduled {
                attempt: 1,
                retry_at: Instant::now(),
                error: "temporary timeout".into(),
            }),
            ..Default::default()
        };
        assert_eq!(terminal_runtime_poll_error(&poll), None);
    }

    #[test]
    fn reconnect_required_lease_failure_is_not_reported_as_terminal_failure() {
        let poll = xmage_client_core::SessionRuntimePoll {
            lifecycle: SessionRuntimeLifecycle::ReconnectRequired,
            lease_renewal: Some(xmage_client_core::LeaseRenewalEvent::ReconnectRequired {
                error: "primary connection became ambiguous".into(),
            }),
            ..Default::default()
        };
        assert_eq!(
            terminal_runtime_poll_error(&poll).as_deref(),
            Some("session requires reconnection after lease renewal: primary connection became ambiguous")
        );
    }

    #[test]
    fn rpc_worker_stopped_is_terminal_but_queue_pressure_is_not() {
        assert!(is_rpc_worker_stopped(&SessionRuntimeError::RpcWorkerStopped));
        assert!(!is_rpc_worker_stopped(&SessionRuntimeError::RpcQueueFull));
    }

    #[test]
    fn callback_wildcard_bind_host_matches_the_primary_address_family() {
        let ipv4: SocketAddr = "127.0.0.1:17171".parse().unwrap();
        let ipv6: SocketAddr = "[2001:db8::1]:17171".parse().unwrap();
        assert_eq!(callback_wildcard_bind_host(ipv4), "0.0.0.0");
        assert_eq!(callback_wildcard_bind_host(ipv6), "::");
    }

    #[test]
    fn optional_callback_object_id_uses_a_null_pointer_when_absent() {
        assert!(optional_c_string(None).is_null());

        let value = optional_c_string(Some("object-id".to_owned()));
        assert!(!value.is_null());
        assert_eq!(unsafe { CStr::from_ptr(value) }.to_str().unwrap(), "object-id");
        unsafe { free_c_string(value) };
    }

    #[test]
    fn leave_table_matches_the_pinned_server_method_signature() {
        let message = InvocationBuilder::new()
            .build_mage_server_call_from_catalog(
                "roomLeaveTableOrTournament",
                &[
                    RpcArgument::String("player-session".into()),
                    RpcArgument::Uuid(0x1234),
                    RpcArgument::Uuid(0x5678),
                ],
                "transport-session",
                &[],
            );
        assert!(message.is_ok(), "pinned roomLeaveTableOrTournament signature should accept session and two UUIDs");
    }

    #[test]
    fn table_remove_matches_the_pinned_server_method_signature() {
        let message = InvocationBuilder::new()
            .build_mage_server_call_from_catalog(
                "tableRemove",
                &[
                    RpcArgument::String("player-session".into()),
                    RpcArgument::Uuid(0x1234),
                    RpcArgument::Uuid(0x5678),
                ],
                "transport-session",
                &[],
            );
        assert!(message.is_ok(), "pinned tableRemove signature should accept session and two UUIDs");
    }

    #[test]
    fn table_creation_defaults_to_stock_saved_player_count_clamped_to_game_type() {
        let game_type = |minimum, maximum| GameTypeOption {
            name: "Test".into(),
            min_players: minimum,
            max_players: maximum,
            num_teams: 0,
            players_per_team: 0,
            use_attack_option: true,
            use_range: true,
        };
        assert_eq!(default_table_player_count(&game_type(2, 10)), 2);
        assert_eq!(default_table_player_count(&game_type(4, 10)), 4);
        assert_eq!(default_table_player_count(&game_type(1, 1)), 1);
    }

    #[test]
    fn limited_match_option_matches_stock_deck_type_rule() {
        assert!(is_limited_deck_type("Limited"));
        assert!(is_limited_deck_type("Limited - Draft"));
        assert!(is_limited_deck_type(
            "Variant Magic - Freeform Unlimited Commander"
        ));
        assert!(!is_limited_deck_type("Standard"));
        assert!(!is_limited_deck_type("Variant Magic - Commander"));
    }

    #[test]
    fn deck_submission_size_matches_server_limit_and_rejects_overflow() {
        let card = |amount| DeckCardEntry {
            amount,
            card_name: "Forest".into(),
            set_code: "M21".into(),
            card_number: "277".into(),
        };
        assert!(validate_total_deck_size(&[card(MAX_DECK_CARDS)], &[]).is_ok());
        assert!(validate_total_deck_size(&[card(MAX_DECK_CARDS)], &[card(1)]).is_err());
        assert!(validate_total_deck_size(&[card(i32::MAX), card(i32::MAX)], &[]).is_err());
    }

    #[test]
    fn c_abi_version_is_explicit() {
        assert_eq!(xmage_ffi_api_version(), 3);
    }

    #[test]
    fn retries_only_transient_initial_transport_failures() {
        assert!(is_retryable_primary_connect_error(&ConnectionError::Closed));
        assert!(is_retryable_primary_connect_error(&ConnectionError::Io(
            std::io::Error::from(ErrorKind::ConnectionRefused)
        )));
        assert!(is_retryable_primary_connect_error(&ConnectionError::Io(
            std::io::Error::from(ErrorKind::TimedOut)
        )));
        assert!(!is_retryable_primary_connect_error(
            &ConnectionError::InvalidStreamHeader
        ));
    }

    #[test]
    fn parses_strict_tagged_catalog_rpc_arguments() {
        let parsed = parse_rpc_arguments_json(
            r#"[
                {"type":"null"},
                {"type":"string","value":"hello"},
                {"type":"boolean","value":true},
                {"type":"integer","value":-42},
                {"type":"long","value":9223372036854775807},
                {"type":"uuid","value":"12345678-9abc-def0-0fed-cba987654321"},
                {"type":"uuidSet","value":["12345678-9abc-def0-0fed-cba987654321","11112222-3333-4444-5555-666677778888"]},
                {"type":"mageVersion","major":1,"minor":4,"release":64,"buildTime":"2026-12-27","releaseInfo":"1.4.64-V1"},
                {"type":"deckCardLists","name":"Fixture","author":"Tester","cards":[{"amount":2,"card_name":"Island","set_code":"M21","card_number":"265"}],"sideboard":[]},
                {"type":"userData","value":{"avatarId":5,"flagName":"custom.png","userSkipPrioritySteps":{"stopOnDeclareAttackers":false}}},
                {"type":"matchOptions","value":{"name":"Fixture","gameType":"Two Player Duel","deckType":"Constructed - Freeform","playerTypes":["HUMAN","HUMAN"],"skillLevel":"CASUAL","matchTimeLimit":"MIN__25","matchBufferTime":"NONE","mulliganType":"GAME_DEFAULT","rated":false,"spectatorsAllowed":true,"limited":false,"multiPlayer":false,"winsNeeded":2}},
                {"type":"matchOptions","value":{"name":"Defaulted"}},
                {"type":"tournamentOptions","value":{"name":"Friday Draft","tournamentType":"SWISS","playerTypes":["HUMAN","HUMAN"],"matchOptions":{"name":""},"limitedOptions":{"numberBoosters":6,"sets":["M21","KHM"]}}},
                {"type":"enum","class":"mage.players.PlayerType","value":"HUMAN"}
            ]"#,
        )
        .unwrap();

        assert_eq!(
            parsed,
            vec![
                RpcArgument::Null,
                RpcArgument::String("hello".into()),
                RpcArgument::Boolean(true),
                RpcArgument::Integer(-42),
                RpcArgument::Long(i64::MAX),
                RpcArgument::Uuid(0x1234_5678_9abc_def0_0fed_cba9_8765_4321),
                RpcArgument::UuidSet(vec![
                    0x1234_5678_9abc_def0_0fed_cba9_8765_4321,
                    0x1111_2222_3333_4444_5555_6666_7777_8888,
                ]),
                RpcArgument::MageVersion {
                    major: 1,
                    minor: 4,
                    release: 64,
                    build_time: "2026-12-27".into(),
                    release_info: "1.4.64-V1".into(),
                },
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
                RpcArgument::UserData(Box::new(MageUserData {
                    avatar_id: 5,
                    flag_name: "custom.png".into(),
                    user_skip_priority_steps: UserSkipPriorityStepsSettings {
                        stop_on_declare_attackers: false,
                        ..UserSkipPriorityStepsSettings::default()
                    },
                    ..MageUserData::default()
                })),
                RpcArgument::MatchOptions(Box::new(MatchOptionsConfig {
                    name: "Fixture".into(),
                    password: None,
                    game_type: "Two Player Duel".into(),
                    deck_type: "Constructed - Freeform".into(),
                    player_types: vec!["HUMAN".into(), "HUMAN".into()],
                    skill_level: "CASUAL".into(),
                    match_time_limit: STOCK_NEW_TABLE_MATCH_TIME_LIMIT.into(),
                    match_buffer_time: "NONE".into(),
                    mulligan_type: "GAME_DEFAULT".into(),
                    rated: false,
                    spectators_allowed: true,
                    limited: false,
                    multi_player: false,
                    wins_needed: 2,
                })),
                RpcArgument::MatchOptions(Box::new(MatchOptionsConfig {
                    name: "Defaulted".into(),
                    password: None,
                    game_type: "Two Player Duel".into(),
                    deck_type: "Constructed - Freeform".into(),
                    player_types: vec!["HUMAN".into(), "HUMAN".into()],
                    skill_level: "CASUAL".into(),
                    match_time_limit: STOCK_NEW_TABLE_MATCH_TIME_LIMIT.into(),
                    match_buffer_time: "NONE".into(),
                    mulligan_type: "GAME_DEFAULT".into(),
                    rated: false,
                    spectators_allowed: true,
                    limited: false,
                    multi_player: false,
                    wins_needed: 2,
                })),
                RpcArgument::TournamentOptions(Box::new(TournamentOptionsConfig {
                    minimum_rating: 0,
                    number_rounds: 0,
                    plane_chase: false,
                    quit_ratio: 0,
                    watching_allowed: true,
                    limited_options: Some(LimitedOptionsConfig {
                        construction_time: 0,
                        is_jumpstart: false,
                        is_random: false,
                        is_reshuffled: false,
                        is_rich_man: false,
                        number_boosters: 6,
                        draft_cube_name: None,
                        jumpstart_packs: None,
                        sets: vec!["M21".into(), "KHM".into()],
                    }),
                    match_options: MatchOptionsConfig {
                        name: String::new(),
                        password: None,
                        game_type: "Two Player Duel".into(),
                        deck_type: "Constructed - Freeform".into(),
                        player_types: vec!["HUMAN".into(), "HUMAN".into()],
                        skill_level: "CASUAL".into(),
                        match_time_limit: STOCK_NEW_TABLE_MATCH_TIME_LIMIT.into(),
                        match_buffer_time: "NONE".into(),
                        mulligan_type: "GAME_DEFAULT".into(),
                        rated: false,
                        spectators_allowed: true,
                        limited: false,
                        multi_player: false,
                        wins_needed: 2,
                    },
                    name: "Friday Draft".into(),
                    password: None,
                    player_types: vec!["HUMAN".into(), "HUMAN".into()],
                    tournament_type: "SWISS".into(),
                })),
                RpcArgument::Enum {
                    class_name: "mage.players.PlayerType".into(),
                    constant: "HUMAN".into(),
                },
            ]
        );
    }

    #[test]
    fn rejects_untyped_or_malformed_catalog_rpc_arguments() {
        for invalid in [
            r#"null"#,
            r#"[1]"#,
            r#"[{"type":"boolean","value":"true"}]"#,
            r#"[{"type":"integer","value":2147483648}]"#,
            r#"[{"type":"long","value":1.5}]"#,
            r#"[{"type":"uuid","value":"not-a-uuid"}]"#,
            r#"[{"type":"uuidSet","value":["not-a-uuid"]}]"#,
            r#"[{"type":"uuidSet","value":["12345678-9abc-def0-0fed-cba987654321","12345678-9abc-def0-0fed-cba987654321"]}]"#,
            r#"[{"type":"uuidSet","value":[1]}]"#,
            r#"[{"type":"mageVersion","major":1,"minor":4,"release":64,"buildTime":"x","releaseInfo":"y","extra":1}]"#,
            r#"[{"type":"mageVersion","major":2147483648,"minor":4,"release":64,"buildTime":"x","releaseInfo":"y"}]"#,
            r#"[{"type":"deckCardLists","name":"","author":"x","cards":[],"sideboard":[]}]"#,
            r#"[{"type":"deckCardLists","name":"x","author":"x","cards":[{"amount":0,"card_name":"Island","set_code":"M21","card_number":"265"}],"sideboard":[]}]"#,
            r#"[{"type":"deckCardLists","name":"x","author":"x","cards":[{"amount":1,"card_name":"Island","set_code":"M21","card_number":"265","extra":true}],"sideboard":[]}]"#,
            r#"[{"type":"deckCardLists","name":"x","author":"x","cards":[],"sideboard":[],"extra":true}]"#,
            r#"[{"type":"userData","value":{"unexpected":true}}]"#,
            r#"[{"type":"userData","value":"not-an-object"}]"#,
            r#"[{"type":"matchOptions","value":{"name":"Fixture","playerTypes":[]}}]"#,
            r#"[{"type":"matchOptions","value":{"name":"   ","playerTypes":["HUMAN"]}}]"#,
            r#"[{"type":"matchOptions","value":{"name":"Fixture","unknown":true}}]"#,
            r#"[{"type":"tournamentOptions","value":{"name":"","tournamentType":"SWISS","playerTypes":["HUMAN"],"matchOptions":{"name":"x"}}}]"#,
            r#"[{"type":"tournamentOptions","value":{"name":"x","tournamentType":"SWISS","playerTypes":["HUMAN"],"limitedOptions":{"sets":["TOO-LONG-SET-CODE-123456789"]}}}]"#,
            r#"[{"type":"enum","class":"mage.players.PlayerType","value":"HUMAN","extra":1}]"#,
            r#"[{"type":"unknown","value":"x"}]"#,
        ] {
            assert!(
                parse_rpc_arguments_json(invalid).is_err(),
                "expected invalid tagged args to be rejected: {invalid}"
            );
        }
    }

    #[test]
    fn bounds_deck_card_lists_entry_count_and_total_quantity() {
        let card = r#"{"amount":1,"card_name":"Island","set_code":"M21","card_number":"265"}"#;
        let entries = std::iter::repeat_n(card, MAX_DECK_CARDS as usize + 1)
            .collect::<Vec<_>>()
            .join(",");
        let too_many_entries = format!(
            r#"[{{"type":"deckCardLists","name":"Fixture","author":"Tester","cards":[{entries}],"sideboard":[]}}]"#
        );
        assert!(parse_rpc_arguments_json(&too_many_entries).is_err());

        let too_many_copies = r#"[{"type":"deckCardLists","name":"Fixture","author":"Tester","cards":[{"amount":2001,"card_name":"Island","set_code":"M21","card_number":"265"}],"sideboard":[]}]"#;
        assert!(parse_rpc_arguments_json(too_many_copies).is_err());
    }

    #[test]
    fn enforces_catalog_rpc_argument_and_json_size_limits() {
        let too_many = format!(
            "[{}]",
            std::iter::repeat_n(r#"{"type":"null"}"#, MAX_RPC_ARGUMENTS + 1)
                .collect::<Vec<_>>()
                .join(",")
        );
        assert!(parse_rpc_arguments_json(&too_many).is_err());
        assert!(parse_rpc_arguments_json(&" ".repeat(MAX_RPC_ARGUMENT_JSON_BYTES + 1)).is_err());
    }

    #[test]
    fn rejects_uuid_sets_above_the_item_limit() {
        let values = (0..=MAX_RPC_SET_ITEMS)
            .map(|value| format!(r#""{value:032x}""#))
            .collect::<Vec<_>>()
            .join(",");
        let input = format!(r#"[{{"type":"uuidSet","value":[{values}]}}]"#);
        let error = parse_rpc_arguments_json(&input).unwrap_err();
        assert!(error.contains("UUID set exceeds"));
    }

    #[test]
    fn bounds_c_abi_rpc_strings_before_copying_them() {
        let method = CString::new("m".repeat(129)).unwrap();
        let arguments = CString::new("[]").unwrap();
        assert!(required_string_bounded(method.as_ptr(), "method", 128).is_err());
        assert_eq!(
            required_string_bounded(arguments.as_ptr(), "arguments_json", 64).unwrap(),
            "[]"
        );
    }

    #[test]
    fn catalog_rpc_parser_feeds_schema_validated_enum_arguments() {
        let args = parse_rpc_arguments_json(
            r#"[{"type":"enum","class":"mage.players.PlayerType","value":"HUMAN"}]"#,
        )
        .unwrap();
        assert!(matches!(args.as_slice(), [RpcArgument::Enum { .. }]));

        let mut valid_arguments = vec![
            RpcArgument::String("player-session".into()),
            RpcArgument::Uuid(0x1234),
            RpcArgument::Uuid(0x5678),
            RpcArgument::String("Alice".into()),
        ];
        valid_arguments.extend(args);
        valid_arguments.extend([
            RpcArgument::Integer(0),
            RpcArgument::Null,
            RpcArgument::String(String::new()),
        ]);
        let valid = InvocationBuilder::new().build_mage_server_call_from_catalog(
            "roomJoinTournament",
            &valid_arguments,
            "transport-session",
            &[],
        );
        assert!(valid.is_ok(), "pinned PlayerType.HUMAN should serialize");

        let invalid = parse_rpc_arguments_json(
            r#"[{"type":"enum","class":"mage.players.PlayerType","value":"NOT_A_PLAYER"}]"#,
        )
        .unwrap();
        let mut invalid_arguments = vec![
            RpcArgument::String("player-session".into()),
            RpcArgument::Uuid(0x1234),
            RpcArgument::Uuid(0x5678),
            RpcArgument::String("Alice".into()),
        ];
        invalid_arguments.extend(invalid);
        invalid_arguments.extend([
            RpcArgument::Integer(0),
            RpcArgument::Null,
            RpcArgument::String(String::new()),
        ]);
        let invalid = InvocationBuilder::new().build_mage_server_call_from_catalog(
            "roomJoinTournament",
            &invalid_arguments,
            "transport-session",
            &[],
        );
        assert!(invalid.is_err(), "unknown Java enum constants must be rejected");
    }

    #[test]
    fn parses_only_schema_pinned_mana_type_values() {
        assert_eq!(parse_mana_type("BLUE").unwrap(), ManaType::Blue);
        assert_eq!(parse_mana_type("COLORLESS").unwrap(), ManaType::Colorless);
        assert!(parse_mana_type("SNOW").is_err());
        assert!(parse_mana_type("blue").is_err());
    }

    #[test]
    fn parses_standard_and_compact_uuids_for_c_abi_requests() {
        let expected = 0x1234_5678_9abc_def0_0fed_cba9_8765_4321_u128;
        assert_eq!(
            parse_uuid_string("12345678-9abc-def0-0fed-cba987654321", "uuid").unwrap(),
            expected
        );
        assert_eq!(
            parse_uuid_string("123456789abcdef00fedcba987654321", "uuid").unwrap(),
            expected
        );
        assert!(parse_uuid_string("12345678-9abc-def0-0fed-cba98765432z", "uuid").is_err());
        assert!(parse_uuid_string("1234", "uuid").is_err());
        assert!(parse_uuid_string("12345678_9abc_def0_0fed_cba987654321", "uuid").is_err());
    }

    #[test]
    fn validates_deck_submission_payload_with_exact_printing_references() {
        let payload: DeckSubmissionPayload = serde_json::from_str(
            r#"{
                "name": "Friday Commander",
                "author": "Alice",
                "cards": [
                    {
                        "amount": 1,
                        "card_name": "Sol Ring",
                        "set_code": "CMM",
                        "card_number": "392"
                    }
                ],
                "sideboard": [
                    {
                        "amount": 1,
                        "card_name": "Swords to Plowshares",
                        "set_code": "CMM",
                        "card_number": "62"
                    }
                ]
            }"#,
        )
        .unwrap();

        let main: Vec<DeckCardEntry> = payload
            .cards
            .into_iter()
            .map(DeckCardEntry::try_from)
            .collect::<Result<_, _>>()
            .unwrap();
        let sideboard: Vec<DeckCardEntry> = payload
            .sideboard
            .into_iter()
            .map(DeckCardEntry::try_from)
            .collect::<Result<_, _>>()
            .unwrap();

        assert_eq!(main[0].card_name, "Sol Ring");
        assert_eq!(main[0].set_code, "CMM");
        assert_eq!(main[0].card_number, "392");
        assert_eq!(sideboard[0].card_name, "Swords to Plowshares");
        assert_eq!(sideboard[0].card_number, "62");

        let invalid = DeckSubmissionCardPayload {
            amount: 0,
            card_name: "Sol Ring".into(),
            set_code: "CMM".into(),
            card_number: "392".into(),
        };
        assert!(DeckCardEntry::try_from(invalid).is_err());
    }

    #[test]
    fn game_snapshot_json_forwards_all_projected_card_collections() {
        let node = |value| Some(xmage_client_core::java_serialization::NodeId(value));
        let cards = || Some(xmage_client_core::CardsViewProjection::default());
        let view = GameSnapshotView {
            stack: node(1),
            stack_cards: cards(),
            revealed: node(2),
            revealed_cards: cards(),
            my_hand: node(3),
            my_hand_cards: cards(),
            my_helper_emblems: node(4),
            my_helper_emblems_cards: cards(),
            ..GameSnapshotView::default()
        };

        let payload = game_snapshot_json(&view);
        for key in ["stack_cards", "revealed_cards", "my_hand", "my_helper_emblems"] {
            assert_eq!(
                payload[key]["entries"].as_array().unwrap().len(),
                0,
                "{key} should expose the typed CardsView"
            );
        }
        assert_eq!(payload["stack_node"], "NodeId(1)");
        assert_eq!(payload["revealed_node"], "NodeId(2)");
        assert_eq!(payload["my_hand_node"], "NodeId(3)");
        assert_eq!(payload["my_helper_emblems_node"], "NodeId(4)");
    }

    #[test]
    fn player_json_forwards_typed_collections_metadata_and_command_objects() {
        use xmage_client_core::events::CommandObjectProjection;
        use xmage_client_core::{CardMapEntryView, CounterView, ManaPoolView};

        let node = |value| Some(xmage_client_core::java_serialization::NodeId(value));
        let cards = || Some(xmage_client_core::CardsViewProjection::default());
        let view = PlayerView {
            buffer_time_left: Some(15),
            controlled: Some(true),
            initiative: Some(true),
            monarch: Some(false),
            passed_all_turns: Some(false),
            passed_turn: Some(true),
            passed_until_end_of_turn: Some(true),
            passed_until_end_step_before_my_turn: Some(false),
            passed_until_next_main: Some(true),
            passed_until_stack_resolved: Some(false),
            priority_time_left_secs: Some(23),
            priority_time_saved_time_ms: Some(4567),
            states_saved_size: Some(8192),
            player_id: node(1),
            player_id_uuid: Some("aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001".into()),
            battlefield: node(2),
            battlefield_cards: cards(),
            battlefield_permanents: Some(vec![CardMapEntryView {
                key_node: node(3),
                key_uuid: Some("12345678-1234-5678-9abc-def012345678".into()),
                card_node: node(4),
                card: Some(CardViewProjection {
                    display_name: Some("Grizzly Bears".into()),
                    ..CardViewProjection::default()
                }),
            }]),
            command_list: node(5),
            command_list_objects: Some(vec![Some(CommandObjectProjection {
                node: xmage_client_core::java_serialization::NodeId(6),
                class_name: Some("mage.view.EmblemView".into()),
                id: node(7),
                id_uuid: Some("bbbbbbbb-cccc-dddd-eeee-ffffffff0001".into()),
                name: Some("Koth Emblem".into()),
                expansion_set_code: Some("SOM".into()),
                image_file_name: Some("SOM-001.jpg".into()),
                image_number: Some(1),
                card_number: Some("001".into()),
                uses_various_art: Some(false),
                rules_node: node(8),
                rules: Some(vec![Some("Mountains you control tap for an additional red mana.".into())]),
                playable_stats_node: node(9),
                playable_stats: None,
                card_view: None,
            })]),
            counters: node(10),
            counters_typed: Some(vec![Some(CounterView {
                count: Some(2),
                name: Some("poison".into()),
            })]),
            exile: node(11),
            exile_cards: cards(),
            graveyard: node(12),
            graveyard_cards: cards(),
            helper_cards: node(13),
            helper_cards_view: cards(),
            mana_pool: node(14),
            mana_pool_typed: Some(ManaPoolView {
                red: Some(2),
                ..ManaPoolView::default()
            }),
            sideboard: node(15),
            sideboard_cards: cards(),
            top_card: node(16),
            top_card_typed: Some(CardViewProjection {
                display_name: Some("Mountain".into()),
                ..CardViewProjection::default()
            }),
            user_data: node(17),
            user_data_typed: Some(xmage_client_core::UserDataProjection::default()),
            ..PlayerView::default()
        };

        let payload = player_json(&view);
        assert_eq!(payload["buffer_time_left"], 15);
        assert_eq!(payload["controlled"], true);
        assert_eq!(payload["initiative"], true);
        assert_eq!(payload["monarch"], false);
        assert_eq!(payload["passed_turn"], true);
        assert_eq!(payload["priority_time_left_secs"], 23);
        assert_eq!(payload["priority_time_saved_time_ms"], 4567);
        assert_eq!(payload["states_saved_size"], 8192);
        assert_eq!(payload["player_id"], "aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001");
        assert_eq!(payload["battlefield_cards"]["entries"].as_array().unwrap().len(), 0);
        assert_eq!(payload["battlefield_permanents"][0]["key_uuid"], "12345678-1234-5678-9abc-def012345678");
        assert_eq!(payload["battlefield_permanents"][0]["card"]["display_name"], "Grizzly Bears");
        assert_eq!(payload["command_list_objects"][0]["class_name"], "mage.view.EmblemView");
        assert_eq!(payload["command_list_objects"][0]["name"], "Koth Emblem");
        assert_eq!(payload["command_list_objects"][0]["rules"][0], "Mountains you control tap for an additional red mana.");
        assert_eq!(payload["exile_cards"]["entries"].as_array().unwrap().len(), 0);
        assert_eq!(payload["graveyard_cards"]["entries"].as_array().unwrap().len(), 0);
        assert_eq!(payload["helper_cards"]["entries"].as_array().unwrap().len(), 0);
        assert_eq!(payload["mana_pool"]["red"], 2);
        assert_eq!(payload["sideboard_cards"]["entries"].as_array().unwrap().len(), 0);
        assert_eq!(payload["top_card"]["display_name"], "Mountain");
        assert_eq!(payload["counters"][0]["count"], 2);
        assert!(payload["user_data"].is_object());
        assert!(payload["user_data"]["flag_name"].is_null());
        assert_eq!(payload["battlefield_node"], "NodeId(2)");
        assert_eq!(payload["command_list_node"], "NodeId(5)");
        assert_eq!(payload["exile_node"], "NodeId(11)");
        assert_eq!(payload["graveyard_node"], "NodeId(12)");
        assert_eq!(payload["helper_cards_node"], "NodeId(13)");
        assert_eq!(payload["mana_pool_node"], "NodeId(14)");
        assert_eq!(payload["sideboard_node"], "NodeId(15)");
        assert_eq!(payload["top_card_node"], "NodeId(16)");
        assert_eq!(payload["user_data_node"], "NodeId(17)");
    }

    #[test]
    fn card_json_includes_ability_source_card_metadata() {
        let source = xmage_client_core::events::AbilitySourceCardProjection {
            node: xmage_client_core::java_serialization::NodeId(2),
            class_name: Some("mage.view.CardView".into()),
            id: Some(xmage_client_core::java_serialization::NodeId(3)),
            id_uuid: Some("aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001".into()),
            name: Some("Skyknight source".into()),
            display_name: Some("Skyknight".into()),
            image_file_name: Some("MKM-001.jpg".into()),
            face_down: Some(false),
        };
        let card = CardViewProjection {
            class_name: Some("mage.view.StackAbilityView".into()),
            ability_source_card: Some(xmage_client_core::java_serialization::NodeId(2)),
            ability_source_card_typed: Some(source),
            ..CardViewProjection::default()
        };
        let payload = card_json(&card);
        assert_eq!(payload["class_name"], "mage.view.StackAbilityView");
        assert_eq!(payload["ability_source_card_node"], "NodeId(2)");
        assert_eq!(payload["ability_source_card"]["node"], "NodeId(2)");
        assert_eq!(payload["ability_source_card"]["id"], "aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001");
        assert_eq!(payload["ability_source_card"]["name"], "Skyknight source");
        assert_eq!(payload["ability_source_card"]["display_name"], "Skyknight");
        assert_eq!(payload["ability_source_card"]["image_file_name"], "MKM-001.jpg");
        assert_eq!(payload["ability_source_card"]["face_down"], false);
        assert!(payload["ability_source_name"].is_null());
    }

    #[test]
    fn game_message_json_includes_typed_choice_options_and_special_rules() {
        let choice = ChoiceViewProjection {
            class_name: Some("mage.choices.ChoiceImpl".into()),
            message: Some("Choose a mode".into()),
            sub_message: Some("Optional selection".into()),
            required: Some(false),
            chosen_normal: Some(true),
            chosen_special: Some(false),
            choices_node: Some(xmage_client_core::java_serialization::NodeId(1)),
            choices: Some(vec![Some("Draw".into()), Some("Discard".into())]),
            key_choices_node: Some(xmage_client_core::java_serialization::NodeId(2)),
            key_choices: Some(vec![OpaqueMapEntryView {
                key_text: Some("left".into()),
                value_string: Some("Left option".into()),
                ..OpaqueMapEntryView::default()
            }]),
            search_enabled: Some(true),
            search_text: Some("Search options".into()),
            hint_type: Some("TEXT".into()),
            special_enabled: Some(true),
            special_can_be_empty: Some(true),
            special_text: Some("Special".into()),
            special_hint: Some("Choose a special action".into()),
            mana_color_choice: Some(false),
            selected_choice: None,
            selected_choice_key: None,
            sort_data_node: Some(xmage_client_core::java_serialization::NodeId(3)),
            sort_data: Some(vec![OpaqueMapEntryView {
                key_text: Some("left".into()),
                value_integer: Some(4),
                ..OpaqueMapEntryView::default()
            }]),
            hint_data_node: Some(xmage_client_core::java_serialization::NodeId(4)),
            hint_data: Some(vec![OpaqueMapEntryView {
                key_text: Some("specialHint".into()),
                value_strings: Some(vec![Some("Choose wisely".into()), None]),
                value_uuids: Some(vec![Some("aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001".into()), None]),
                ..OpaqueMapEntryView::default()
            }]),
        };
        let message = GameClientMessageView {
            choice: Some(xmage_client_core::java_serialization::NodeId(5)),
            choice_class_name: Some("mage.choices.ChoiceImpl".into()),
            choice_typed: Some(choice),
            ..GameClientMessageView::default()
        };
        let payload = game_message_json(&message);
        assert_eq!(payload["choice_class_name"], "mage.choices.ChoiceImpl");
        assert_eq!(payload["choice"]["required"], false);
        assert_eq!(payload["choice"]["chosen_normal"], true);
        assert_eq!(payload["choice"]["chosen_special"], false);
        assert_eq!(payload["choice"]["choices"][0], "Draw");
        assert_eq!(payload["choice"]["choices"][1], "Discard");
        assert_eq!(payload["choice"]["key_choices"][0]["key_text"], "left");
        assert_eq!(payload["choice"]["key_choices"][0]["value_string"], "Left option");
        assert_eq!(payload["choice"]["special_enabled"], true);
        assert_eq!(payload["choice"]["special_can_be_empty"], true);
        assert_eq!(payload["choice"]["search_enabled"], true);
        assert_eq!(payload["choice"]["sort_data_node"], "NodeId(3)");
        assert_eq!(payload["choice"]["sort_data"][0]["value_integer"], 4);
        assert_eq!(payload["choice"]["hint_data_node"], "NodeId(4)");
        assert_eq!(payload["choice"]["hint_data"][0]["value_strings"][0], "Choose wisely");
        assert!(payload["choice"]["hint_data"][0]["value_strings"][1].is_null());
        assert_eq!(
            payload["choice"]["hint_data"][0]["value_uuids"][0],
            "aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001"
        );
        assert!(payload["choice"]["hint_data"][0]["value_uuids"][1].is_null());
    }

    #[test]
    fn game_message_json_includes_general_choice_values_and_null_rules() {
        let choice = ChoiceViewProjection {
            class_name: Some("mage.choices.ChoiceImpl".into()),
            message: Some("Choose a mode".into()),
            sub_message: Some("Optional action".into()),
            required: Some(false),
            chosen_normal: None,
            chosen_special: None,
            choices_node: Some(xmage_client_core::java_serialization::NodeId(10)),
            choices: Some(vec![Some("Draw".into()), Some("Discard".into())]),
            key_choices_node: Some(xmage_client_core::java_serialization::NodeId(11)),
            key_choices: Some(vec![OpaqueMapEntryView {
                key_text: Some("left".into()),
                value_string: Some("Left option".into()),
                ..OpaqueMapEntryView::default()
            }]),
            search_enabled: Some(true),
            search_text: Some("Search".into()),
            hint_type: Some("TEXT".into()),
            special_enabled: Some(true),
            special_can_be_empty: Some(true),
            special_text: Some("Special".into()),
            special_hint: Some("Choose a special action".into()),
            mana_color_choice: Some(false),
            selected_choice: None,
            selected_choice_key: None,
            sort_data_node: Some(xmage_client_core::java_serialization::NodeId(12)),
            sort_data: None,
            hint_data_node: Some(xmage_client_core::java_serialization::NodeId(13)),
            hint_data: None,
        };
        let message = GameClientMessageView {
            choice: Some(xmage_client_core::java_serialization::NodeId(9)),
            choice_class_name: Some("mage.choices.ChoiceImpl".into()),
            choice_typed: Some(choice),
            ..GameClientMessageView::default()
        };

        let payload = game_message_json(&message);
        assert_eq!(payload["choice_class_name"], "mage.choices.ChoiceImpl");
        assert_eq!(payload["choice"]["class_name"], "mage.choices.ChoiceImpl");
        assert_eq!(payload["choice"]["message"], "Choose a mode");
        assert_eq!(payload["choice"]["required"], false);
        assert_eq!(payload["choice"]["choices"][0], "Draw");
        assert_eq!(payload["choice"]["choices"][1], "Discard");
        assert_eq!(payload["choice"]["key_choices"][0]["key_text"], "left");
        assert_eq!(payload["choice"]["key_choices"][0]["value_string"], "Left option");
        assert_eq!(payload["choice"]["special_enabled"], true);
        assert_eq!(payload["choice"]["special_can_be_empty"], true);
        assert_eq!(payload["choice"]["search_enabled"], true);
        assert_eq!(payload["choice"]["sort_data_node"], "NodeId(12)");
        assert_eq!(payload["choice"]["hint_data_node"], "NodeId(13)");
    }

    #[test]
    fn game_message_json_includes_typed_card_views_and_prompt_options() {
        let node = |value| Some(xmage_client_core::java_serialization::NodeId(value));
        let view = GameClientMessageView {
            cards_view1_typed: Some(xmage_client_core::CardsViewProjection::default()),
            cards_view2_typed: Some(xmage_client_core::CardsViewProjection::default()),
            targets: node(8),
            target_value_class_names: Some(vec![
                Some("mage.view.CardView".into()),
                None,
            ]),
            target_ids: Some(vec![Some("aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001".into())]),
            game_view_typed: Some(xmage_client_core::GameSnapshotView {
                turn: Some(12),
                phase: Some("COMBAT".into()),
                active_player_name: Some("Alice".into()),
                ..xmage_client_core::GameSnapshotView::default()
            }),
            multi_amount_messages: Some(vec![Some(MultiAmountMessageView {
                default_value: Some(2),
                min: Some(0),
                max: Some(10),
                message: Some("Choose red mana".into()),
            })]),
            options_entries: Some(vec![
                OpaqueMapEntryView {
                    key_text: Some("header".into()),
                    value_string: Some("Distribute mana".into()),
                    ..OpaqueMapEntryView::default()
                },
                OpaqueMapEntryView {
                    key_text: Some("canCancel".into()),
                    value_node: node(7),
                    value_class_name: Some("java.lang.Boolean".into()),
                    value_boolean: Some(true),
                    ..OpaqueMapEntryView::default()
                },
                OpaqueMapEntryView {
                    key_text: Some("possibleTargets".into()),
                    value_uuids: Some(vec![
                        Some("aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001".into()),
                        None,
                    ]),
                    ..OpaqueMapEntryView::default()
                },
                OpaqueMapEntryView {
                    key_text: Some("hintLines".into()),
                    value_strings: Some(vec![Some("Choose carefully".into()), None]),
                    ..OpaqueMapEntryView::default()
                },
            ]),
            ..GameClientMessageView::default()
        };
        let payload = game_message_json(&view);
        assert_eq!(
            payload["cards_view1"]["entries"].as_array().unwrap().len(),
            0
        );
        assert_eq!(
            payload["cards_view2"]["entries"].as_array().unwrap().len(),
            0
        );
        assert!(payload["cards_view1_node"].is_null());
        assert!(payload["cards_view2_node"].is_null());
        assert_eq!(payload["game_view"]["type"], "game_snapshot");
        assert_eq!(payload["game_view"]["turn"], 12);
        assert_eq!(payload["game_view"]["phase"], "COMBAT");
        assert_eq!(payload["game_view"]["active_player_name"], "Alice");
        assert!(payload["game_view_node"].is_null());
        assert_eq!(payload["multi_amount_messages"][0]["default_value"], 2);
        assert_eq!(payload["multi_amount_messages"][0]["min"], 0);
        assert_eq!(payload["multi_amount_messages"][0]["max"], 10);
        assert_eq!(payload["multi_amount_messages"][0]["message"], "Choose red mana");
        assert_eq!(payload["options_entries"][0]["key_text"], "header");
        assert_eq!(payload["options_entries"][0]["value_string"], "Distribute mana");
        assert_eq!(payload["options_entries"][1]["key_text"], "canCancel");
        assert_eq!(payload["options_entries"][1]["value_boolean"], true);
        assert_eq!(
            payload["options_entries"][2]["value_uuids"][0],
            "aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001"
        );
        assert!(payload["options_entries"][2]["value_uuids"][1].is_null());
        assert_eq!(payload["options_entries"][3]["value_strings"][0], "Choose carefully");
        assert_eq!(payload["targets_node"], "NodeId(8)");
        assert_eq!(payload["target_value_class_names"][0], "mage.view.CardView");
        assert!(payload["target_value_class_names"][1].is_null());
        assert_eq!(payload["target_ids"][0], "aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001");
        assert!(payload["options_entries"][3]["value_strings"][1].is_null());
    }

    #[test]
    fn card_json_exposes_schema_backed_metadata_and_retains_opaque_nodes() {
        let node = |value| Some(xmage_client_core::java_serialization::NodeId(value));
        let card = CardViewProjection {
            game_object: Some(true),
            is_choosable: Some(true),
            is_selected: Some(false),
            uses_various_art: Some(true),
            controlled_by_owner: Some(true),
            extra_deck_card: Some(false),
            face_down: Some(true),
            flip_card: Some(false),
            hide_info: Some(false),
            image_number: Some(17),
            in_viewer_only: Some(true),
            is_double_faced_card: Some(true),
            is_split_card: Some(true),
            original_is_copy: Some(false),
            paid: Some(true),
            rotate: Some(false),
            transformable: Some(true),
            transformed: Some(false),
            alternate_name: Some("Alias".into()),
            image_file_name: Some("M21-013.jpg".into()),
            ability_type: Some("ACTIVATED".into()),
            ability: node(1),
            art_rect: node(2),
            banded_cards: node(3),
            banded_card_uuids: Some(vec![Some("aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001".into())]),
            card_icons: node(4),
            counters: node(5),
            counters_typed: Some(vec![Some(xmage_client_core::CounterView {
                count: Some(3),
                name: Some("charge".into()),
            })]),
            frame_color: node(6),
            frame_style: Some("MODERN".into()),
            left_split_name: Some("Fire".into()),
            left_split_rules: Some(vec![Some("Fire deals 2 damage.".into())]),
            mage_object_type: Some("SPELL".into()),
            paired_card: node(7),
            paired_card_uuid: Some("aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001".into()),
            parent_id: node(8),
            parent_id_uuid: Some("bbbbbbbb-cccc-dddd-eeee-ffff00000002".into()),
            target_uuids: Some(vec![Some("aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001".into())]),
            targets: node(9),
            sub_types: node(14),
            sub_types_typed: Some(xmage_client_core::SubTypesProjection {
                is_all_creature_types: Some(true),
                is_all_nonbasic_land_types: Some(false),
            }),
            permanent: Some(xmage_client_core::PermanentViewProjection {
                attached_controller_differs: Some(true),
                attached_to_permanent: Some(true),
                cloaked: Some(true),
                disguised: Some(true),
                flipped: Some(true),
                manifested: Some(true),
                morphed: Some(true),
                mutated: Some(true),
                attached_to: node(10),
                attached_to_uuid: Some("aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001".into()),
                attachments: node(11),
                attachment_uuids: Some(vec![Some("bbbbbbbb-cccc-dddd-eeee-ffff00000002".into())]),
                mutate_view: node(12),
                original: node(13),
                damage: Some(4),
                tapped: Some(true),
                ..xmage_client_core::PermanentViewProjection::default()
            }),
            ..CardViewProjection::default()
        };

        let json = card_json(&card);
        assert_eq!(json["game_object"], true);
        assert_eq!(json["is_choosable"], true);
        assert_eq!(json["image_number"], 17);
        assert_eq!(json["is_split_card"], true);
        assert_eq!(json["alternate_name"], "Alias");
        assert_eq!(json["image_file_name"], "M21-013.jpg");
        assert_eq!(json["ability_type"], "ACTIVATED");
        assert_eq!(json["left_split_name"], "Fire");
        assert_eq!(json["left_split_rules"][0], "Fire deals 2 damage.");
        assert_eq!(json["frame_style"], "MODERN");
        assert_eq!(json["mage_object_type"], "SPELL");
        assert_eq!(json["banded_card_uuids"][0], "aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001");
        assert_eq!(json["target_uuids"][0], "aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001");
        assert_eq!(json["paired_card_uuid"], "aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001");
        assert_eq!(json["parent_id_uuid"], "bbbbbbbb-cccc-dddd-eeee-ffff00000002");
        assert_eq!(json["counters"][0]["name"], "charge");
        assert_eq!(json["counters"][0]["count"], 3);
        assert_eq!(json["sub_types_node"], "NodeId(14)");
        assert_eq!(json["sub_types"]["is_all_creature_types"], true);
        assert_eq!(json["sub_types"]["is_all_nonbasic_land_types"], false);
        assert_eq!(json["ability_node"], "NodeId(1)");
        assert_eq!(json["art_rect_node"], "NodeId(2)");
        assert_eq!(json["card_icons_node"], "NodeId(4)");
        assert_eq!(json["permanent"]["attached_controller_differs"], true);
        assert_eq!(json["permanent"]["attached_to_permanent"], true);
        assert_eq!(json["permanent"]["cloaked"], true);
        assert_eq!(json["permanent"]["disguised"], true);
        assert_eq!(json["permanent"]["flipped"], true);
        assert_eq!(json["permanent"]["manifested"], true);
        assert_eq!(json["permanent"]["morphed"], true);
        assert_eq!(json["permanent"]["mutated"], true);
        assert_eq!(json["permanent"]["attached_to_uuid"], "aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001");
        assert_eq!(json["permanent"]["attachment_uuids"][0], "bbbbbbbb-cccc-dddd-eeee-ffff00000002");
        assert_eq!(json["permanent"]["mutate_view_node"], "NodeId(12)");
        assert_eq!(json["permanent"]["original_node"], "NodeId(13)");
    }

    #[test]
    fn opaque_callback_payloads_include_bounded_structured_values() {
        use xmage_client_core::java_serialization::{GraphBuilder, JavaString, ValueNode};

        let mut builder = GraphBuilder::new();
        let node = builder.reserve_node().unwrap();
        builder
            .define_node(node, ValueNode::String(JavaString::from("future callback payload")))
            .unwrap();
        builder.add_root(node).unwrap();
        let graph = builder.finish().unwrap();
        let payload = TypedCallbackPayload::Opaque {
            class_name: Some("mage.view.FutureCallbackView".into()),
            node,
        };

        let value = payload_json(&payload, &graph);
        assert_eq!(value["type"], "opaque");
        assert_eq!(value["class_name"], "mage.view.FutureCallbackView");
        assert!(!value.as_object().unwrap().contains_key("node"));
        assert_eq!(value["value"]["kind"], "string");
        assert_eq!(value["value"]["value"], "future callback payload");
    }

    #[test]
    fn event_kind_strings_are_stable_and_not_debug_formatted() {
        assert_eq!(
            event_kind_name(ClientEventKind::Prompt(
                xmage_client_core::PromptEventKind::GetAmount
            )),
            "prompt.get_amount"
        );
        assert_eq!(
            event_kind_name(ClientEventKind::Update(
                xmage_client_core::UpdateEventKind::GameSnapshotWithInform
            )),
            "update.game_snapshot_with_inform"
        );
        assert_eq!(
            event_kind_name(ClientEventKind::Message(
                xmage_client_core::MessageEventKind::Chat
            )),
            "message.chat"
        );
    }
}
