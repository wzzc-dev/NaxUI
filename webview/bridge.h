#ifndef NAXUI_WEBVIEW_BRIDGE_H
#define NAXUI_WEBVIEW_BRIDGE_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

#define WV_BRIDGE_QUEUE_CAP 64
#define WV_BRIDGE_MAX_ID 64
#define WV_BRIDGE_MAX_NAME 96
#define WV_BRIDGE_MAX_PATH 4096
#define WV_BRIDGE_MAX_REASON 256
#define WV_BRIDGE_MAX_SUBS 32
#define WV_BRIDGE_MAX_ORIGINS 32
#define WV_BRIDGE_MAX_SCHEMES 16
#define WV_BRIDGE_MAX_PROTOCOLS 8
#define WV_BRIDGE_MAX_PERMISSIONS 16
#define WV_BRIDGE_MAX_PENDING 256

typedef struct wv_bridge wv_bridge;

typedef enum {
    WV_RECEIVE_LEGACY = 0,
    WV_RECEIVE_REQUEST = 1,
    WV_RECEIVE_EVENT = 2,
    WV_RECEIVE_REJECTED = 3
} wv_receive_result;

typedef enum {
    WV_URL_NAVIGATION = 0,
    WV_URL_EXTERNAL = 1,
    WV_URL_DOWNLOAD = 2
} wv_url_kind;

typedef enum {
    WV_RESOLVE_DOWNLOAD = 0,
    WV_RESOLVE_PRINT = 1,
    WV_RESOLVE_DROP = 2,
    WV_RESOLVE_PROTOCOL = 3
} wv_resolve_kind;

wv_bridge *wv_bridge_new(void);
void wv_bridge_free(wv_bridge *bridge);

int wv_bridge_configure(wv_bridge *bridge, const char *json,
                        char *error, size_t error_len);
int wv_bridge_configured(const wv_bridge *bridge);
const char *wv_bridge_config_error(const wv_bridge *bridge);
void wv_bridge_set_platform(wv_bridge *bridge, const char *platform);

wv_receive_result wv_bridge_receive(wv_bridge *bridge, const char *text,
                                    size_t len, char *error,
                                    size_t error_len);

const char *wv_bridge_take_native_request(wv_bridge *bridge);
const char *wv_bridge_take_host_request(wv_bridge *bridge);
const char *wv_bridge_take_native_event(wv_bridge *bridge);
void wv_bridge_pop_native_request(wv_bridge *bridge);
void wv_bridge_pop_host_request(wv_bridge *bridge);
void wv_bridge_pop_native_event(wv_bridge *bridge);
const char *wv_bridge_peek_outbound(wv_bridge *bridge);
void wv_bridge_pop_outbound(wv_bridge *bridge);

int wv_bridge_respond_ok(wv_bridge *bridge, const char *id,
                         const char *result_json, char *error,
                         size_t error_len);
int wv_bridge_respond_error(wv_bridge *bridge, const char *id,
                            const char *code, const char *message);

int wv_bridge_subscribe_native(wv_bridge *bridge, const char *event);
int wv_bridge_unsubscribe_native(wv_bridge *bridge, const char *event);
int wv_bridge_subscribe_page(wv_bridge *bridge, const char *event);
int wv_bridge_unsubscribe_page(wv_bridge *bridge, const char *event);

int wv_bridge_emit(wv_bridge *bridge, const char *event,
                   const char *payload_json);
int wv_bridge_emit_native_event(wv_bridge *bridge, const char *event,
                                const char *payload_json);

int wv_bridge_check_url(wv_bridge *bridge, const char *url,
                        wv_url_kind kind, char *reason, size_t reason_len);
int wv_bridge_check_download_url(wv_bridge *bridge, const char *url,
                                 char *reason, size_t reason_len);
int wv_bridge_external_open_enabled(const wv_bridge *bridge);
int wv_bridge_check_permission(const wv_bridge *bridge,
                               const char *permission);

int wv_bridge_resolve_file(wv_bridge *bridge, wv_resolve_kind kind,
                           const char *relative_or_absolute, char *out,
                           size_t out_len, char *reason, size_t reason_len);
int wv_bridge_resolve_protocol_path(wv_bridge *bridge, const char *scheme,
                                    const char *url_path, char *out,
                                    size_t out_len, char *reason,
                                    size_t reason_len);
int wv_bridge_protocol_root(wv_bridge *bridge, const char *scheme,
                            char *out, size_t out_len);
int wv_bridge_protocol_scheme_at(const wv_bridge *bridge, int index,
                                 char *out, size_t out_len);
int wv_bridge_protocol_count(const wv_bridge *bridge);
long long wv_bridge_max_download_bytes(const wv_bridge *bridge);

int wv_bridge_deliver_drop_paths(wv_bridge *bridge, const char *paths_json);
int wv_bridge_process_drop_request(wv_bridge *bridge, const char *id,
                                   const char *payload, char *error,
                                   size_t error_len);

int wv_schema_method_known(const char *method);
int wv_schema_event_known(const char *event);
int wv_schema_method_handler(const char *method);
int wv_bridge_parse_request(const char *raw, char *id, size_t id_len,
                            char *method, size_t method_len,
                            char *payload, size_t payload_len,
                            char *reason, size_t reason_len);
int wv_bridge_get_string_field(const char *json, const char *key,
                               char *out, size_t out_len);

enum {
    WV_SCHEMA_HANDLER_UNKNOWN = 0,
    WV_SCHEMA_HANDLER_SHARED = 1,
    WV_SCHEMA_HANDLER_NATIVE = 2,
    WV_SCHEMA_HANDLER_HOST = 3
};

const char *wv_bridge_last_error(const wv_bridge *bridge);
void wv_bridge_set_last_error(wv_bridge *bridge, const char *text);
unsigned long wv_bridge_dropped_count(const wv_bridge *bridge);

/* Test-only helpers used by tests/webview_policy. */
int wv_test_path_within_root(const char *root, const char *candidate);
int wv_test_safe_filename(const char *filename);
int wv_test_parse_origin(const char *url, char *scheme, size_t scheme_len,
                         char *origin, size_t origin_len);

#ifdef __cplusplus
}
#endif

#endif
