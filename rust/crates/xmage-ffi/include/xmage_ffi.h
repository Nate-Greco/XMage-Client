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
    int32_t client_major;
    int32_t client_minor;
    int32_t client_release;
    const char *client_build_time;
    const char *client_release_info;
    uint32_t connect_timeout_ms;
    uint32_t io_timeout_ms;
    uint32_t callback_gap_timeout_ms;
} XmageSessionOptions;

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

/* 1 = event returned, 0 = no event ready, -1 = error. */
int32_t xmage_session_next_event(
    XmageSessionHandle *handle,
    XmageOwnedEvent **event_out,
    char **error_out
);

/* Consumes the handle and attempts orderly remote and local cleanup. */
int32_t xmage_session_shutdown(
    XmageSessionHandle *handle,
    char **error_out
);

void xmage_event_free(XmageOwnedEvent *event);
void xmage_string_free(char *value);

#ifdef __cplusplus
}
#endif

#endif /* XMAGE_FFI_H */
