#ifndef XMAGE_FFI_H
#define XMAGE_FFI_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct XmageSessionHandle XmageSessionHandle;

typedef struct XmageSessionOptions {
    const char *primary_host;
    uint16_t primary_port;
    const char *callback_host;
    uint16_t callback_port;
    const char *username;
    const char *password;
    const char *transport_session_id;
    const char *player_session_id;
    const char *restore_session_id;
    const char *lease_session_id;
    const char *lease_pinger_id;
    const char *listener_id;
    const char *user_id_str;
    const char *user_flag;
    int32_t client_major;
    int32_t client_minor;
    int32_t client_release;
    const char *client_build_time;
    const char *client_release_info;
    uint32_t connect_timeout_ms;
    uint32_t io_timeout_ms;
    uint32_t callback_gap_timeout_ms;
} XmageSessionOptions;

/*
 * event_kind is a stable dot-separated identifier, for example:
 *   message.chat
 *   table.joined
 *   update.game_snapshot
 *   prompt.get_amount
 *   client_local.redraw_game_gui
 * payload_json is a UTF-8 JSON object with a "type" field and known typed
 * projections. Nested values that are not projected remain represented by
 * node identifiers; raw_wire_bytes always retains the original callback
 * record independently of the JSON projection.
 */
typedef struct XmageOwnedEvent {
    int32_t message_id;
    char *method_name;
    char *event_kind;
    char *object_id;
    char *payload_json;
    uint8_t *raw_wire_bytes;
    size_t raw_wire_length;
} XmageOwnedEvent;

uint32_t xmage_ffi_api_version(void);

XmageSessionHandle *xmage_session_start(
    const XmageSessionOptions *options,
    char **error_out
);

/*
 * Classified startup variant: error_code_out receives 0 on success,
 * 1 for transient initial TCP/ObjectStream transport failures, and 2 for
 * configuration, authentication, protocol, or other non-retryable failures.
 * Only error code 1 is safe for bounded automatic retry.
 */
XmageSessionHandle *xmage_session_start_with_error_code(
    const XmageSessionOptions *options,
    char **error_out,
    int32_t *error_code_out
);

/* 1 = event returned, 0 = no event ready, -1 = error. */
int32_t xmage_session_next_event(
    XmageSessionHandle *handle,
    XmageOwnedEvent **event_out,
    char **error_out
);

/* Lifecycle: 0 = active, 1 = callback recovery, 2 = reconnect required,
 * 3 = failed, 4 = shutting down, 5 = closed. */
int32_t xmage_session_lifecycle(
    XmageSessionHandle *handle,
    uint32_t *lifecycle_out,
    char **error_out
);

/*
 * Typed prompt responses are queued on the serialized RPC worker. Queue calls
 * return immediately with a call ID; poll separately while xmage_session_next_event
 * continues dispatching callbacks. poll: 0 = pending, 1 = success, -1 = error.
 * UUID inputs accept canonical hyphenated or 32-hex-digit forms.
 */
int32_t xmage_session_send_player_boolean(
    XmageSessionHandle *handle,
    const char *game_id,
    const char *player_session_id,
    uint8_t value,
    uint64_t *call_id_out,
    char **error_out
);

int32_t xmage_session_send_player_integer(
    XmageSessionHandle *handle,
    const char *game_id,
    const char *player_session_id,
    int32_t value,
    uint64_t *call_id_out,
    char **error_out
);

int32_t xmage_session_send_player_string(
    XmageSessionHandle *handle,
    const char *game_id,
    const char *player_session_id,
    const char *value,
    uint64_t *call_id_out,
    char **error_out
);

int32_t xmage_session_send_player_uuid(
    XmageSessionHandle *handle,
    const char *game_id,
    const char *player_session_id,
    const char *value_uuid,
    uint64_t *call_id_out,
    char **error_out
);

int32_t xmage_session_send_player_mana_type(
    XmageSessionHandle *handle,
    const char *first_uuid,
    const char *second_uuid,
    const char *player_session_id,
    const char *mana_type,
    uint64_t *call_id_out,
    char **error_out
);

/*
 * Queue any pinned MageServer RPC using the supported tagged argument forms below.
 * Rust validates the selected method's exact signature against the 70-method catalog;
 * arbitrary Java objects and untyped JSON maps are rejected.
 * arguments_json is a JSON array of tagged objects: {"type":"string","value":"..."},
 * {"type":"boolean","value":true}, {"type":"integer","value":1},
 * {"type":"long","value":1}, {"type":"uuid","value":"..."},
 * {"type":"uuidSet","value":["...","..."]},
 * {"type":"mageVersion","major":1,"minor":4,"release":64,
 *  "buildTime":"...","releaseInfo":"..."},
 * {"type":"deckCardLists","name":"...","author":"...",
 *  "cards":[{"amount":1,"card_name":"...","set_code":"...","card_number":"..."}],
 *  "sideboard":[]},
 * {"type":"userData","value":{"avatarId":1,"flagName":"world.png"}},
 * {"type":"matchOptions","value":{"name":"...","playerTypes":["HUMAN","HUMAN"]}},
 * {"type":"tournamentOptions","value":{"name":"...","tournamentType":"SWISS",
 *  "playerTypes":["HUMAN","HUMAN"],"matchOptions":{"name":"..."}}},
 * {"type":"enum","class":"mage.players.PlayerType","value":"HUMAN"},
 * or {"type":"null"}. These are the complete tagged argument forms; use dedicated
 * typed convenience methods where available.
 * Poll call_id_out through xmage_session_poll_catalog_rpc_json to receive the
 * bounded Java result projection; use xmage_session_poll_catalog_rpc for
 * completion-only polling.
 */
int32_t xmage_session_call_json(
    XmageSessionHandle *handle,
    const char *method,
    const char *arguments_json,
    uint64_t *call_id_out,
    char **error_out
);

/*
 * Return the authenticated server's game/deck/player lobby choices as an
 * allocated UTF-8 JSON object. Release json_out with xmage_string_free.
 */
int32_t xmage_session_get_lobby_options(
    XmageSessionHandle *handle,
    char **json_out,
    char **error_out
);

/*
 * Queue a read-only main-room table query. Rust first resolves the main room
 * UUID through serverGetMainRoomId, then calls roomGetAllTables on the
 * serialized RPC worker.
 */
int32_t xmage_session_queue_table_list(
    XmageSessionHandle *handle,
    uint64_t *call_id_out,
    char **error_out
);

/*
 * Queue MageServer.roomCreateTable using the server's cached main-room UUID
 * and a schema-built MatchOptions object. Poll the call with xmage_session_poll_rpc.
 * password may be NULL or an empty string for an unprotected table.
 */
int32_t xmage_session_create_table(
    XmageSessionHandle *handle,
    const char *player_session_id,
    const char *table_name,
    const char *game_type,
    const char *deck_type,
    const char *password,
    uint64_t *call_id_out,
    char **error_out
);

/*
 * Poll a queued roomCreateTable request. 0 = pending, 1 = table_id_out contains
 * an allocated UUID string, -1 = failed. Release table_id_out with xmage_string_free.
 */
int32_t xmage_session_poll_created_table(
    XmageSessionHandle *handle,
    uint64_t call_id,
    char **table_id_out,
    char **error_out
);

/*
 * Queue MageServer.roomJoinTable with the currently selected human player's
 * name and a JSON DeckCardLists payload. Deck JSON uses snake_case keys:
 * name, author, cards and sideboard; card entries use amount, card_name,
 * set_code and card_number. Poll the call with xmage_session_poll_rpc.
 */
int32_t xmage_session_join_table(
    XmageSessionHandle *handle,
    const char *player_session_id,
    const char *table_id,
    const char *player_name,
    const char *deck_json,
    const char *password,
    uint64_t *call_id_out,
    char **error_out
);

/* Queue MageServer.matchStart after all seats are occupied. The owner must
 * explicitly start the waiting match; poll with xmage_session_poll_rpc.
 */
int32_t xmage_session_start_match(
    XmageSessionHandle *handle,
    const char *player_session_id,
    const char *table_id,
    uint64_t *call_id_out,
    char **error_out
);

/* Queue MageServer.matchQuit for a player in a running game. This is distinct
 * from roomLeaveTableOrTournament, which is rejected after a match starts.
 */
int32_t xmage_session_match_quit(
    XmageSessionHandle *handle,
    const char *game_id,
    const char *player_session_id,
    uint64_t *call_id_out,
    char **error_out
);

/* Queue MageServer.tableRemove after a failed owner join to roll back
 * the table created moments earlier. Poll with xmage_session_poll_rpc.
 */
int32_t xmage_session_remove_table(
    XmageSessionHandle *handle,
    const char *player_session_id,
    const char *table_id,
    uint64_t *call_id_out,
    char **error_out
);

/* Leave a table after a successful join using the stock
 * roomLeaveTableOrTournament RPC. This is distinct from tableRemove, which
 * rolls back a table when the creator's join was rejected.
 */
int32_t xmage_session_leave_table(
    XmageSessionHandle *handle,
    const char *player_session_id,
    const char *table_id,
    uint64_t *call_id_out,
    char **error_out
);

/*
 * Queue MageServer.roomWatchTable using the main-room UUID resolved by the
 * latest table-list query. Poll the returned call ID with xmage_session_poll_rpc.
 */
int32_t xmage_session_watch_table(
    XmageSessionHandle *handle,
    const char *player_session_id,
    const char *table_id,
    uint64_t *call_id_out,
    char **error_out
);

/*
 * Poll a queued table-list query. 0 = pending, 1 = json_out contains an
 * allocated UTF-8 JSON array, -1 = failed. Release json_out via xmage_string_free.
 */
int32_t xmage_session_poll_table_list(
    XmageSessionHandle *handle,
    uint64_t call_id,
    char **json_out,
    char **error_out
);

/* 0 = pending, 1 = completed successfully, -1 = failed. */
int32_t xmage_session_poll_rpc(
    XmageSessionHandle *handle,
    uint64_t call_id,
    char **error_out
);

/*
 * Poll a schema-catalogued generic RPC. A Boolean false is a valid server
 * result, not a prompt rejection. Returns 0 while pending, 1 when complete,
 * or -1 on error. This completion-only API does not yet return result graphs.
 */
int32_t xmage_session_poll_catalog_rpc(
    XmageSessionHandle *handle,
    uint64_t call_id,
    char **error_out
);

/*
 * Poll a schema-catalogued RPC and return a bounded JSON projection of its
 * Java result graph. Boolean false is preserved as a value. Returns 0 while
 * pending, 1 when json_out is populated, or -1 on error. Free with
 * xmage_string_free.
 */
int32_t xmage_session_poll_catalog_rpc_json(
    XmageSessionHandle *handle,
    uint64_t call_id,
    char **json_out,
    char **error_out
);

/* Releases local pending state; the remote request may already be in flight. */
int32_t xmage_session_cancel_rpc(
    XmageSessionHandle *handle,
    uint64_t call_id,
    char **error_out
);

/* Consumes the handle and attempts orderly remote and local cleanup. */
int32_t xmage_session_shutdown(
    XmageSessionHandle *handle,
    char **error_out
);

/* Same cleanup, but retain the user's tables/games until server timeout. */
int32_t xmage_session_shutdown_keep_games_active(
    XmageSessionHandle *handle,
    char **error_out
);

void xmage_event_free(XmageOwnedEvent *event);
void xmage_string_free(char *value);

#ifdef __cplusplus
}
#endif

#endif /* XMAGE_FFI_H */
