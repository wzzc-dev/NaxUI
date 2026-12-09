#if defined(__APPLE__)
#if !defined(_DARWIN_C_SOURCE)
#define _DARWIN_C_SOURCE 1
#endif
#elif !defined(_WIN32) && !defined(_DEFAULT_SOURCE)
#define _DEFAULT_SOURCE 1
#endif

#include "bridge.h"

#include <ctype.h>
#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#if defined(_WIN32)
#include <direct.h>
#include <io.h>
#include <wchar.h>
#include <windows.h>
#define WV_PATH_SEP '\\'
#ifndef PATH_MAX
#define PATH_MAX 4096
#endif
#else
#include <sys/stat.h>
#include <unistd.h>
#define WV_PATH_SEP '/'
#ifndef PATH_MAX
#define PATH_MAX 4096
#endif
#endif

#include "generated/bridge_generated.h"

#ifndef NAXUI_SCHEMA_MAX_MESSAGE_BYTES
#define NAXUI_SCHEMA_MAX_MESSAGE_BYTES 65536
#endif

#define WV_JSON_MAX_NODES 768
#define WV_JSON_STR_BUF 32768
#define WV_REASON_MAX WV_BRIDGE_MAX_REASON

typedef struct {
    int type;
    int first_child;
    int next;
    const char *raw_start;
    const char *raw_end;
    const char *key;
    int key_len;
    size_t str_off;
    size_t str_len;
    double number;
    int boolean;
} wv_json_node;

typedef struct {
    const char *text;
    size_t len;
    size_t pos;
    wv_json_node nodes[WV_JSON_MAX_NODES];
    int count;
    char strings[WV_JSON_STR_BUF];
    size_t strings_used;
    char error[192];
} wv_json;

enum {
    WV_JSON_NULL = 0,
    WV_JSON_BOOL,
    WV_JSON_NUMBER,
    WV_JSON_STRING,
    WV_JSON_ARRAY,
    WV_JSON_OBJECT
};

typedef struct {
    char *items[WV_BRIDGE_QUEUE_CAP];
    size_t lengths[WV_BRIDGE_QUEUE_CAP];
    int head;
    int tail;
    int count;
    unsigned long dropped;
} wv_queue;

typedef struct {
    char scheme[64];
    char root[WV_BRIDGE_MAX_PATH];
} wv_protocol_entry;

typedef struct {
    char name[64];
    int allow;
} wv_permission_entry;

typedef struct {
    char id[WV_BRIDGE_MAX_ID + 1];
    int pending;
    int recent;
    time_t started;
} wv_request_entry;

struct wv_bridge {
    int configured;
    char config_error[256];
    char last_error[WV_BRIDGE_MAX_REASON];
    char platform[32];
    size_t max_message;

    char nav_schemes[WV_BRIDGE_MAX_SCHEMES][32];
    int nav_scheme_count;
    char nav_origins[WV_BRIDGE_MAX_ORIGINS][256];
    int nav_origin_count;
    char external_schemes[WV_BRIDGE_MAX_SCHEMES][32];
    int external_scheme_count;
    int external_open;

    char download_root[WV_BRIDGE_MAX_PATH];
    char download_origins[WV_BRIDGE_MAX_ORIGINS][256];
    int download_origin_count;
    long long max_download_bytes;
    char print_root[WV_BRIDGE_MAX_PATH];
    char drop_root[WV_BRIDGE_MAX_PATH];

    wv_protocol_entry protocols[WV_BRIDGE_MAX_PROTOCOLS];
    int protocol_count;
    wv_permission_entry permissions[WV_BRIDGE_MAX_PERMISSIONS];
    int permission_count;

    char page_subs[WV_BRIDGE_MAX_SUBS][64];
    int page_sub_count;
    char native_subs[WV_BRIDGE_MAX_SUBS][64];
    int native_sub_count;

    wv_request_entry requests[WV_BRIDGE_MAX_PENDING];
    int request_count;
    unsigned long next_request_slot;

    wv_queue native_requests;
    wv_queue host_requests;
    wv_queue native_events;
    wv_queue outbound;

    char scratch[NAXUI_SCHEMA_MAX_MESSAGE_BYTES + 1];
    unsigned long dropped;
};

static void wv_set_error(char *error, size_t error_len, const char *text) {
    if (!error || error_len == 0) return;
    snprintf(error, error_len, "%s", text ? text : "");
}

static void wv_bridge_error(wv_bridge *bridge, const char *text) {
    if (!bridge) return;
    snprintf(bridge->last_error, sizeof(bridge->last_error), "%s",
             text ? text : "");
}

void wv_bridge_set_last_error(wv_bridge *bridge, const char *text) {
    wv_bridge_error(bridge, text);
}

static int wv_ascii_equal(const char *a, const char *b) {
    if (!a || !b) return 0;
    while (*a && *b) {
        if (tolower((unsigned char) *a) != tolower((unsigned char) *b)) return 0;
        a++;
        b++;
    }
    return *a == 0 && *b == 0;
}

static void wv_copy(char *out, size_t out_len, const char *value) {
    if (!out || out_len == 0) return;
    snprintf(out, out_len, "%s", value ? value : "");
}

/* ---------- small JSON parser ---------- */

static void wv_json_skip(wv_json *json) {
    while (json->pos < json->len) {
        char c = json->text[json->pos];
        if (c != ' ' && c != '\t' && c != '\r' && c != '\n') break;
        json->pos++;
    }
}

static int wv_json_fail(wv_json *json, const char *message) {
    snprintf(json->error, sizeof(json->error), "%s at byte %zu", message,
             json->pos);
    return -1;
}

static int wv_json_new(wv_json *json, int type) {
    if (json->count >= WV_JSON_MAX_NODES) return -1;
    int index = json->count++;
    memset(&json->nodes[index], 0, sizeof(json->nodes[index]));
    json->nodes[index].type = type;
    json->nodes[index].first_child = -1;
    json->nodes[index].next = -1;
    json->nodes[index].raw_start = json->text + json->pos;
    return index;
}

static int wv_json_utf8(wv_json *json, unsigned codepoint) {
    if (codepoint == 0) return -1;
    if (json->strings_used + 4 >= WV_JSON_STR_BUF) return -1;
    if (codepoint <= 0x7f) {
        json->strings[json->strings_used++] = (char) codepoint;
    } else if (codepoint <= 0x7ff) {
        json->strings[json->strings_used++] = (char) (0xc0 | (codepoint >> 6));
        json->strings[json->strings_used++] = (char) (0x80 | (codepoint & 0x3f));
    } else if (codepoint <= 0xffff) {
        json->strings[json->strings_used++] = (char) (0xe0 | (codepoint >> 12));
        json->strings[json->strings_used++] =
            (char) (0x80 | ((codepoint >> 6) & 0x3f));
        json->strings[json->strings_used++] = (char) (0x80 | (codepoint & 0x3f));
    } else {
        json->strings[json->strings_used++] = (char) (0xf0 | (codepoint >> 18));
        json->strings[json->strings_used++] =
            (char) (0x80 | ((codepoint >> 12) & 0x3f));
        json->strings[json->strings_used++] =
            (char) (0x80 | ((codepoint >> 6) & 0x3f));
        json->strings[json->strings_used++] = (char) (0x80 | (codepoint & 0x3f));
    }
    return 0;
}

static int wv_json_hex4(wv_json *json, unsigned *value) {
    if (json->pos + 4 > json->len) return -1;
    unsigned out = 0;
    for (int i = 0; i < 4; i++) {
        char c = json->text[json->pos++];
        out <<= 4;
        if (c >= '0' && c <= '9') out |= (unsigned) (c - '0');
        else if (c >= 'a' && c <= 'f') out |= (unsigned) (c - 'a' + 10);
        else if (c >= 'A' && c <= 'F') out |= (unsigned) (c - 'A' + 10);
        else return -1;
    }
    *value = out;
    return 0;
}

static int wv_json_string(wv_json *json, int node_index) {
    json->pos++;
    size_t start = json->strings_used;
    while (json->pos < json->len) {
        unsigned char c = (unsigned char) json->text[json->pos++];
        if (c == '"') {
            wv_json_node *node = &json->nodes[node_index];
            node->str_off = start;
            node->str_len = json->strings_used - start;
            if (json->strings_used + 1 >= WV_JSON_STR_BUF) return -1;
            json->strings[json->strings_used++] = 0;
            node->raw_end = json->text + json->pos;
            return 0;
        }
        if (c < 0x20) return wv_json_fail(json, "control character in string");
        if (c != '\\') {
            if (json->strings_used + 1 >= WV_JSON_STR_BUF) return -1;
            json->strings[json->strings_used++] = (char) c;
            continue;
        }
        if (json->pos >= json->len) return -1;
        c = (unsigned char) json->text[json->pos++];
        char decoded = 0;
        switch (c) {
        case '"': decoded = '"'; break;
        case '\\': decoded = '\\'; break;
        case '/': decoded = '/'; break;
        case 'b': decoded = '\b'; break;
        case 'f': decoded = '\f'; break;
        case 'n': decoded = '\n'; break;
        case 'r': decoded = '\r'; break;
        case 't': decoded = '\t'; break;
        case 'u': {
            unsigned codepoint = 0;
            if (wv_json_hex4(json, &codepoint)) return -1;
            if (codepoint >= 0xd800 && codepoint <= 0xdbff &&
                json->pos + 6 <= json->len &&
                json->text[json->pos] == '\\' &&
                json->text[json->pos + 1] == 'u') {
                json->pos += 2;
                unsigned low = 0;
                if (wv_json_hex4(json, &low)) return -1;
                if (low >= 0xdc00 && low <= 0xdfff) {
                    codepoint = 0x10000 +
                        ((codepoint - 0xd800) << 10) + (low - 0xdc00);
                }
            }
            if (wv_json_utf8(json, codepoint)) return -1;
            continue;
        }
        default:
            return wv_json_fail(json, "invalid escape");
        }
        if (json->strings_used + 1 >= WV_JSON_STR_BUF) return -1;
        json->strings[json->strings_used++] = decoded;
    }
    return wv_json_fail(json, "unterminated string");
}

static int wv_json_value(wv_json *json);

static int wv_json_array(wv_json *json, int node_index) {
    json->pos++;
    int last = -1;
    wv_json_skip(json);
    if (json->pos < json->len && json->text[json->pos] == ']') {
        json->pos++;
        json->nodes[node_index].raw_end = json->text + json->pos;
        return 0;
    }
    while (json->pos < json->len) {
        int child = wv_json_value(json);
        if (child < 0) return -1;
        if (last < 0) json->nodes[node_index].first_child = child;
        else json->nodes[last].next = child;
        last = child;
        wv_json_skip(json);
        if (json->pos >= json->len) return -1;
        char c = json->text[json->pos++];
        if (c == ']') {
            json->nodes[node_index].raw_end = json->text + json->pos;
            return 0;
        }
        if (c != ',') return wv_json_fail(json, "expected comma or ]");
        wv_json_skip(json);
    }
    return wv_json_fail(json, "unterminated array");
}

static int wv_json_object(wv_json *json, int node_index) {
    json->pos++;
    int last = -1;
    wv_json_skip(json);
    if (json->pos < json->len && json->text[json->pos] == '}') {
        json->pos++;
        json->nodes[node_index].raw_end = json->text + json->pos;
        return 0;
    }
    while (json->pos < json->len) {
        if (json->text[json->pos] != '"') return wv_json_fail(json, "expected key");
        int key_index = wv_json_new(json, WV_JSON_STRING);
        if (key_index < 0) return -1;
        if (wv_json_string(json, key_index)) return -1;
        wv_json_skip(json);
        if (json->pos >= json->len || json->text[json->pos++] != ':') {
            return wv_json_fail(json, "expected colon");
        }
        wv_json_skip(json);
        int value = wv_json_value(json);
        if (value < 0) return -1;
        json->nodes[value].key =
            json->strings + json->nodes[key_index].str_off;
        json->nodes[value].key_len = (int) json->nodes[key_index].str_len;
        if (last < 0) json->nodes[node_index].first_child = value;
        else json->nodes[last].next = value;
        last = value;
        wv_json_skip(json);
        if (json->pos >= json->len) return -1;
        char c = json->text[json->pos++];
        if (c == '}') {
            json->nodes[node_index].raw_end = json->text + json->pos;
            return 0;
        }
        if (c != ',') return wv_json_fail(json, "expected comma or }");
        wv_json_skip(json);
    }
    return wv_json_fail(json, "unterminated object");
}

static int wv_json_number(wv_json *json, int node_index) {
    const char *start = json->text + json->pos;
    while (json->pos < json->len) {
        char c = json->text[json->pos];
        if ((c >= '0' && c <= '9') || c == '-' || c == '+' || c == '.' ||
            c == 'e' || c == 'E') {
            json->pos++;
        } else {
            break;
        }
    }
    if (start == json->text + json->pos) return -1;
    char temp[96];
    size_t length = (size_t) (json->text + json->pos - start);
    if (length >= sizeof(temp)) return -1;
    memcpy(temp, start, length);
    temp[length] = 0;
    char *end = NULL;
    errno = 0;
    double value = strtod(temp, &end);
    if (errno != 0 || !end || *end != 0) return -1;
    json->nodes[node_index].number = value;
    json->nodes[node_index].raw_end = json->text + json->pos;
    return 0;
}

static int wv_json_value(wv_json *json) {
    wv_json_skip(json);
    if (json->pos >= json->len) return -1;
    char c = json->text[json->pos];
    if (c == '{') {
        int index = wv_json_new(json, WV_JSON_OBJECT);
        if (index < 0) return -1;
        if (wv_json_object(json, index)) return -1;
        return index;
    }
    if (c == '[') {
        int index = wv_json_new(json, WV_JSON_ARRAY);
        if (index < 0) return -1;
        if (wv_json_array(json, index)) return -1;
        return index;
    }
    if (c == '"') {
        int index = wv_json_new(json, WV_JSON_STRING);
        if (index < 0) return -1;
        if (wv_json_string(json, index)) return -1;
        return index;
    }
    if (c == 't' && json->pos + 4 <= json->len &&
        memcmp(json->text + json->pos, "true", 4) == 0) {
        int index = wv_json_new(json, WV_JSON_BOOL);
        if (index < 0) return -1;
        json->nodes[index].boolean = 1;
        json->pos += 4;
        json->nodes[index].raw_end = json->text + json->pos;
        return index;
    }
    if (c == 'f' && json->pos + 5 <= json->len &&
        memcmp(json->text + json->pos, "false", 5) == 0) {
        int index = wv_json_new(json, WV_JSON_BOOL);
        if (index < 0) return -1;
        json->nodes[index].boolean = 0;
        json->pos += 5;
        json->nodes[index].raw_end = json->text + json->pos;
        return index;
    }
    if (c == 'n' && json->pos + 4 <= json->len &&
        memcmp(json->text + json->pos, "null", 4) == 0) {
        int index = wv_json_new(json, WV_JSON_NULL);
        if (index < 0) return -1;
        json->pos += 4;
        json->nodes[index].raw_end = json->text + json->pos;
        return index;
    }
    if (c == '-' || (c >= '0' && c <= '9')) {
        int index = wv_json_new(json, WV_JSON_NUMBER);
        if (index < 0) return -1;
        if (wv_json_number(json, index)) return -1;
        return index;
    }
    return wv_json_fail(json, "invalid value");
}

static int wv_json_parse(wv_json *json, const char *text, size_t len) {
    memset(json, 0, sizeof(*json));
    json->text = text;
    json->len = len;
    int root = wv_json_value(json);
    if (root < 0) return -1;
    wv_json_skip(json);
    if (json->pos != json->len) return wv_json_fail(json, "trailing data");
    return root;
}

static const char *wv_json_string_value(const wv_json *json, int index) {
    if (index < 0 || index >= json->count) return NULL;
    if (json->nodes[index].type != WV_JSON_STRING) return NULL;
    return json->strings + json->nodes[index].str_off;
}

static int wv_json_get(const wv_json *json, int object, const char *key) {
    if (object < 0 || object >= json->count) return -1;
    if (json->nodes[object].type != WV_JSON_OBJECT) return -1;
    int child = json->nodes[object].first_child;
    while (child >= 0) {
        const wv_json_node *node = &json->nodes[child];
        if (node->key && node->key_len == (int) strlen(key) &&
            memcmp(node->key, key, node->key_len) == 0) {
            return child;
        }
        child = node->next;
    }
    return -1;
}

static int wv_json_get_string(const wv_json *json, int object,
                              const char *key, const char **out) {
    int value = wv_json_get(json, object, key);
    const char *text = wv_json_string_value(json, value);
    if (!text) return -1;
    if (out) *out = text;
    return 0;
}

/* ---------- bounded queue ---------- */

static void wv_queue_clear(wv_queue *queue) {
    for (int i = 0; i < queue->count; i++) {
        int index = (queue->head + i) % WV_BRIDGE_QUEUE_CAP;
        free(queue->items[index]);
        queue->items[index] = NULL;
    }
    queue->head = queue->tail = queue->count = 0;
}

static int wv_queue_push(wv_queue *queue, const char *text, size_t len) {
    if (!queue || !text) return -1;
    if (len > NAXUI_SCHEMA_MAX_MESSAGE_BYTES) return -1;
    if (queue->count >= WV_BRIDGE_QUEUE_CAP) {
        free(queue->items[queue->head]);
        queue->items[queue->head] = NULL;
        queue->head = (queue->head + 1) % WV_BRIDGE_QUEUE_CAP;
        queue->count--;
        queue->dropped++;
    }
    char *copy = (char *) malloc(len + 1);
    if (!copy) return -1;
    memcpy(copy, text, len);
    copy[len] = 0;
    int index = queue->tail;
    queue->items[index] = copy;
    queue->lengths[index] = len;
    queue->tail = (queue->tail + 1) % WV_BRIDGE_QUEUE_CAP;
    queue->count++;
    return 0;
}

static const char *wv_queue_peek(wv_queue *queue) {
    if (!queue || queue->count == 0) return NULL;
    return queue->items[queue->head];
}

static void wv_queue_pop(wv_queue *queue) {
    if (!queue || queue->count == 0) return;
    free(queue->items[queue->head]);
    queue->items[queue->head] = NULL;
    queue->head = (queue->head + 1) % WV_BRIDGE_QUEUE_CAP;
    queue->count--;
}

/* ---------- JSON writer ---------- */

typedef struct {
    char *out;
    size_t cap;
    size_t len;
    int failed;
} wv_writer;

static void wv_write_raw(wv_writer *writer, const char *text, size_t len) {
    if (writer->failed) return;
    if (writer->len + len + 1 > writer->cap) {
        writer->failed = 1;
        return;
    }
    memcpy(writer->out + writer->len, text, len);
    writer->len += len;
    writer->out[writer->len] = 0;
}

static void wv_write_cstr(wv_writer *writer, const char *text) {
    wv_write_raw(writer, text ? text : "", text ? strlen(text) : 0);
}

static void wv_write_json_string(wv_writer *writer, const char *text) {
    wv_write_raw(writer, "\"", 1);
    if (text) {
        for (const unsigned char *cursor = (const unsigned char *) text;
             *cursor; cursor++) {
            char escaped[8];
            switch (*cursor) {
            case '"': wv_write_raw(writer, "\\\"", 2); break;
            case '\\': wv_write_raw(writer, "\\\\", 2); break;
            case '\b': wv_write_raw(writer, "\\b", 2); break;
            case '\f': wv_write_raw(writer, "\\f", 2); break;
            case '\n': wv_write_raw(writer, "\\n", 2); break;
            case '\r': wv_write_raw(writer, "\\r", 2); break;
            case '\t': wv_write_raw(writer, "\\t", 2); break;
            default:
                if (*cursor < 0x20) {
                    snprintf(escaped, sizeof(escaped), "\\u%04x", *cursor);
                    wv_write_cstr(writer, escaped);
                } else {
                    wv_write_raw(writer, (const char *) cursor, 1);
                }
                break;
            }
        }
    }
    wv_write_raw(writer, "\"", 1);
}

static int wv_valid_json_value(const char *json) {
    if (!json) return 0;
    wv_json parsed;
    int root = wv_json_parse(&parsed, json, strlen(json));
    return root >= 0 && (parsed.nodes[root].type == WV_JSON_OBJECT ||
                         parsed.nodes[root].type == WV_JSON_ARRAY);
}

/* ---------- request bookkeeping ---------- */

static void wv_refresh_requests(wv_bridge *bridge) {
    time_t now = time(NULL);
    for (int i = 0; i < bridge->request_count; i++) {
        wv_request_entry *entry = &bridge->requests[i];
        if (entry->pending && now - entry->started > 120) {
            entry->pending = 0;
            entry->recent = 1;
        }
    }
}

static wv_request_entry *wv_find_request(wv_bridge *bridge, const char *id) {
    for (int i = 0; i < bridge->request_count; i++) {
        if (bridge->requests[i].id[0] &&
            strcmp(bridge->requests[i].id, id) == 0) {
            return &bridge->requests[i];
        }
    }
    return NULL;
}

static wv_request_entry *wv_add_request(wv_bridge *bridge, const char *id) {
    wv_refresh_requests(bridge);
    wv_request_entry *existing = wv_find_request(bridge, id);
    if (existing && (existing->pending || existing->recent)) return NULL;
    wv_request_entry *slot = NULL;
    for (int i = 0; i < bridge->request_count; i++) {
        if (bridge->requests[i].id[0] == 0) {
            slot = &bridge->requests[i];
            break;
        }
    }
    if (!slot) {
        if (bridge->request_count < WV_BRIDGE_MAX_PENDING) {
            slot = &bridge->requests[bridge->request_count++];
        } else {
            slot = &bridge->requests[
                bridge->next_request_slot++ % WV_BRIDGE_MAX_PENDING];
        }
    }
    memset(slot, 0, sizeof(*slot));
    snprintf(slot->id, sizeof(slot->id), "%s", id);
    slot->pending = 1;
    slot->started = time(NULL);
    return slot;
}

static int wv_complete_request(wv_bridge *bridge, const char *id) {
    wv_request_entry *entry = wv_find_request(bridge, id);
    if (!entry) return -2;
    if (!entry->pending) return entry->recent ? -3 : -2;
    entry->pending = 0;
    entry->recent = 1;
    return 0;
}

static int wv_valid_id(const char *id) {
    if (!id || !*id) return 0;
    size_t length = strlen(id);
    if (length > WV_BRIDGE_MAX_ID) return 0;
    for (size_t i = 0; i < length; i++) {
        char c = id[i];
        if (!(isalnum((unsigned char) c) || c == '.' || c == '_' ||
              c == ':' || c == '-')) {
            return 0;
        }
    }
    return 1;
}

static int wv_name_in_list(const char *name, const char **list, int count) {
    if (!name || !list) return 0;
    for (int i = 0; i < count; i++) {
        if (list[i] && strcmp(name, list[i]) == 0) return 1;
    }
    return 0;
}

static int wv_name_in_fixed(const char *name, const char (*list)[32], int count) {
    if (!name) return 0;
    for (int i = 0; i < count; i++) {
        if (strcmp(name, list[i]) == 0) return 1;
    }
    return 0;
}

static int wv_name_in_64(const char *name, const char (*list)[64], int count) {
    if (!name) return 0;
    for (int i = 0; i < count; i++) {
        if (strcmp(name, list[i]) == 0) return 1;
    }
    return 0;
}

/* ---------- URL and path policy ---------- */

static int wv_is_alpha(char c) {
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z');
}

static void wv_lower_ascii(char *text) {
    if (!text) return;
    while (*text) {
        *text = (char) tolower((unsigned char) *text);
        text++;
    }
}

int wv_test_parse_origin(const char *url, char *scheme, size_t scheme_len,
                         char *origin, size_t origin_len) {
    if (scheme && scheme_len) scheme[0] = 0;
    if (origin && origin_len) origin[0] = 0;
    if (!url || !*url || !wv_is_alpha(url[0])) return -1;
    const char *cursor = url;
    const char *scheme_end = strchr(cursor, ':');
    if (!scheme_end || scheme_end == cursor) return -1;
    size_t slen = (size_t) (scheme_end - cursor);
    if (slen >= 32) return -1;
    for (size_t i = 0; i < slen; i++) {
        char c = cursor[i];
        if (!(isalnum((unsigned char) c) || c == '+' || c == '-' || c == '.')) {
            return -1;
        }
    }
    if (scheme && scheme_len) {
        snprintf(scheme, scheme_len, "%.*s", (int) slen, cursor);
        wv_lower_ascii(scheme);
    }
    const char *after = scheme_end + 1;
    if (after[0] != '/' || after[1] != '/') {
        return 0;
    }
    const char *authority = after + 2;
    const char *end = authority;
    while (*end && *end != '/' && *end != '?' && *end != '#') end++;
    if (end == authority) return -1;
    for (const char *p = authority; p < end; p++) {
        if (*p == '@' || (unsigned char) *p < 0x21 || *p == ' ' ||
            *p == '\\') {
            return -1;
        }
    }
    const char *host_end = end;
    int has_port = 0;
    const char *port_start = NULL;
    for (const char *p = authority; p < end; p++) {
        if (*p == ':') {
            if (has_port) return -1;
            has_port = 1;
            host_end = p;
            port_start = p + 1;
        }
    }
    if (host_end == authority) return -1;
    for (const char *p = authority; p < host_end; p++) {
        char c = *p;
        if (!(isalnum((unsigned char) c) || c == '.' || c == '-' ||
              c == '[' || c == ']' || c == ':')) {
            return -1;
        }
    }
    char host[192];
    size_t hlen = (size_t) (host_end - authority);
    if (hlen >= sizeof(host)) return -1;
    memcpy(host, authority, hlen);
    host[hlen] = 0;
    wv_lower_ascii(host);
    int default_port = 0;
    char port[16] = "";
    if (has_port) {
        size_t plen = (size_t) (end - port_start);
        if (plen == 0 || plen >= sizeof(port)) return -1;
        for (size_t i = 0; i < plen; i++) {
            if (!isdigit((unsigned char) port_start[i])) return -1;
        }
        memcpy(port, port_start, plen);
        port[plen] = 0;
        if ((strcmp(scheme, "http") == 0 && strcmp(port, "80") == 0) ||
            (strcmp(scheme, "https") == 0 && strcmp(port, "443") == 0)) {
            default_port = 1;
        }
    }
    if (origin && origin_len) {
        if (default_port || !has_port) {
            snprintf(origin, origin_len, "%s://%s", scheme, host);
        } else {
            snprintf(origin, origin_len, "%s://%s:%s", scheme, host, port);
        }
    }
    return 0;
}

static int wv_url_has_controls(const char *url) {
    if (!url) return 1;
    for (const unsigned char *p = (const unsigned char *) url; *p; p++) {
        if (*p < 0x20 || *p == 0x7f || *p == '\\') return 1;
    }
    return 0;
}

static int wv_scheme_denied(const char *scheme) {
    return scheme && (strcmp(scheme, "javascript") == 0 ||
                      strcmp(scheme, "data") == 0 ||
                      strcmp(scheme, "file") == 0 ||
                      strcmp(scheme, "blob") == 0 ||
                      strcmp(scheme, "about") == 0);
}

int wv_bridge_check_url(wv_bridge *bridge, const char *url,
                        wv_url_kind kind, char *reason, size_t reason_len) {
    if (reason && reason_len) reason[0] = 0;
    if (!bridge || !bridge->configured) {
        wv_set_error(reason, reason_len, "policy is not configured");
        return 0;
    }
    if (!url || !*url || wv_url_has_controls(url)) {
        wv_set_error(reason, reason_len, "URL is empty or malformed");
        return 0;
    }
    if (strcmp(url, "about:blank") == 0 && kind == WV_URL_NAVIGATION) {
        return 1;
    }
    char scheme[32];
    char origin[256];
    if (wv_test_parse_origin(url, scheme, sizeof(scheme),
                             origin, sizeof(origin)) != 0) {
        wv_set_error(reason, reason_len, "URL is malformed");
        return 0;
    }
    if (wv_scheme_denied(scheme)) {
        wv_set_error(reason, reason_len, "scheme is denied by the host");
        return 0;
    }
    if (!origin[0] && kind == WV_URL_NAVIGATION) {
        wv_set_error(reason, reason_len,
                     "navigation URL must be an absolute hierarchical URL");
        return 0;
    }
    const char *after_scheme = strchr(url, ':');
    if (!origin[0] && after_scheme &&
        after_scheme[1] == 0) {
        wv_set_error(reason, reason_len, "URL has no target");
        return 0;
    }
    if (kind == WV_URL_EXTERNAL && !bridge->external_open) {
        wv_set_error(reason, reason_len,
                     "external URL opening is not enabled by policy");
        return 0;
    }
    if (kind == WV_URL_DOWNLOAD) {
        if (!(strcmp(scheme, "http") == 0 || strcmp(scheme, "https") == 0)) {
            wv_set_error(reason, reason_len,
                         "download scheme must be http or https");
            return 0;
        }
        if (!origin[0]) {
            wv_set_error(reason, reason_len,
                         "download URL has no origin");
            return 0;
        }
        int allowed = 0;
        for (int i = 0; i < bridge->download_origin_count; i++) {
            if (strcmp(origin, bridge->download_origins[i]) == 0) {
                allowed = 1;
                break;
            }
        }
        if (!allowed) {
            wv_set_error(reason, reason_len,
                         "download origin is not allowlisted");
            return 0;
        }
        return 1;
    }
    const char (*schemes)[32] = kind == WV_URL_EXTERNAL
        ? bridge->external_schemes : bridge->nav_schemes;
    int scheme_count = kind == WV_URL_EXTERNAL
        ? bridge->external_scheme_count : bridge->nav_scheme_count;
    if (!wv_name_in_fixed(scheme, schemes, scheme_count)) {
        wv_set_error(reason, reason_len, "scheme is not allowlisted");
        return 0;
    }
    if (strcmp(scheme, "http") == 0 || strcmp(scheme, "https") == 0 ||
        strcmp(scheme, "ws") == 0 || strcmp(scheme, "wss") == 0) {
        if (!origin[0]) {
            wv_set_error(reason, reason_len, "URL has no authority");
            return 0;
        }
        int allowed = 0;
        if (kind == WV_URL_EXTERNAL) {
            if (bridge->external_open) allowed = 1;
        } else {
            for (int i = 0; i < bridge->nav_origin_count; i++) {
                if (strcmp(origin, bridge->nav_origins[i]) == 0) {
                    allowed = 1;
                    break;
                }
            }
        }
        if (!allowed) {
            wv_set_error(reason, reason_len, "origin is not allowlisted");
            return 0;
        }
    }
    return 1;
}

int wv_bridge_check_download_url(wv_bridge *bridge, const char *url,
                                 char *reason, size_t reason_len) {
    return wv_bridge_check_url(bridge, url, WV_URL_DOWNLOAD, reason,
                               reason_len);
}

int wv_bridge_external_open_enabled(const wv_bridge *bridge) {
    return bridge && bridge->external_open ? 1 : 0;
}

static int wv_permission_supported(const char *permission) {
    static const char *supported[] = {
        "camera", "microphone", "notifications", "geolocation",
        "clipboard-read", "clipboard-write"
    };
    for (size_t i = 0; i < sizeof(supported) / sizeof(supported[0]); i++) {
        if (strcmp(permission, supported[i]) == 0) return 1;
    }
    return 0;
}

int wv_bridge_check_permission(const wv_bridge *bridge,
                               const char *permission) {
    if (!bridge || !bridge->configured || !permission ||
        !wv_permission_supported(permission)) {
        return 0;
    }
    for (int i = 0; i < bridge->permission_count; i++) {
        if (strcmp(bridge->permissions[i].name, permission) == 0) {
            return bridge->permissions[i].allow ? 1 : 0;
        }
    }
    return 0;
}

static int wv_is_sep(char c) {
    return c == '/' || c == '\\';
}

static int wv_path_is_absolute(const char *path) {
    if (!path || !*path) return 0;
#if defined(_WIN32)
    if (path[0] == '\\' && path[1] == '\\') return 1;
    if (isalpha((unsigned char) path[0]) && path[1] == ':' &&
        wv_is_sep(path[2])) {
        return 1;
    }
    return 0;
#else
    return path[0] == '/';
#endif
}

static int wv_valid_custom_scheme(const char *scheme) {
    if (!scheme || !*scheme || !isalpha((unsigned char) scheme[0])) return 0;
    for (const char *cursor = scheme; *cursor; cursor++) {
        unsigned char c = (unsigned char) *cursor;
        if (!(isalnum(c) || c == '+' || c == '-' || c == '.')) return 0;
    }
    static const char *reserved[] = {
        "about", "blob", "data", "file", "http", "https", "javascript",
        "mailto", "ws", "wss"
    };
    for (size_t i = 0; i < sizeof(reserved) / sizeof(reserved[0]); i++) {
        if (wv_ascii_equal(scheme, reserved[i])) return 0;
    }
    return 1;
}

static int wv_has_dotdot(const char *path) {
    if (!path) return 1;
    const char *p = path;
    while (*p) {
        while (*p && wv_is_sep(*p)) p++;
        const char *start = p;
        while (*p && !wv_is_sep(*p)) p++;
        size_t length = (size_t) (p - start);
        if (length == 2 && start[0] == '.' && start[1] == '.') return 1;
    }
    return 0;
}

static int wv_percent_decode(const char *input, char *out, size_t out_len) {
    size_t used = 0;
    for (size_t i = 0; input && input[i]; i++) {
        unsigned char c = (unsigned char) input[i];
        if (c == '%') {
            if (!input[i + 1] || !input[i + 2]) return -1;
            int hi = input[i + 1];
            int lo = input[i + 2];
            hi = isdigit(hi) ? hi - '0' :
                (hi >= 'a' && hi <= 'f' ? hi - 'a' + 10 :
                 (hi >= 'A' && hi <= 'F' ? hi - 'A' + 10 : -1));
            lo = isdigit(lo) ? lo - '0' :
                (lo >= 'a' && lo <= 'f' ? lo - 'a' + 10 :
                 (lo >= 'A' && lo <= 'F' ? lo - 'A' + 10 : -1));
            if (hi < 0 || lo < 0) return -1;
            c = (unsigned char) ((hi << 4) | lo);
            if (c == 0 || c < 0x20) return -1;
            i += 2;
        }
        if (used + 1 >= out_len) return -1;
        out[used++] = (char) c;
    }
    if (out_len) out[used] = 0;
    return 0;
}

int wv_test_safe_filename(const char *filename) {
    if (!filename || !*filename) return 0;
    size_t len = strlen(filename);
    if (len > 240) return 0;
    if (strcmp(filename, ".") == 0 || strcmp(filename, "..") == 0) return 0;
    if (strstr(filename, "..")) return 0;
    for (size_t i = 0; i < len; i++) {
        unsigned char c = (unsigned char) filename[i];
        if (c < 0x20 || c == '/' || c == '\\' || c == ':' || c == '*' ||
            c == '?' || c == '"' || c == '<' || c == '>' || c == '|') {
            return 0;
        }
    }
    return 1;
}

#if defined(_WIN32)
static int wv_utf8_to_wide_path(const char *text, wchar_t *out,
                                size_t out_chars) {
    if (!text || !out || out_chars == 0) return 0;
    int written = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text, -1,
                                      out, (int) out_chars);
    if (written <= 0 || (size_t) written > out_chars) return 0;
    out[out_chars - 1] = 0;
    return 1;
}

static int wv_wide_to_utf8_path(const wchar_t *text, char *out,
                                size_t out_len) {
    if (!text || !out || out_len == 0) return 0;
    int written = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, text, -1,
                                      out, (int) out_len, NULL, NULL);
    return written > 0 && (size_t) written <= out_len;
}

static void wv_strip_windows_final_prefix(wchar_t *path) {
    if (!path) return;
    if (wcsncmp(path, L"\\\\?\\UNC\\", 8) == 0) {
        size_t length = wcslen(path + 8);
        memmove(path + 2, path + 8, (length + 1) * sizeof(wchar_t));
        path[0] = L'\\';
        path[1] = L'\\';
        return;
    }
    if (wcsncmp(path, L"\\\\?\\", 4) == 0) {
        memmove(path, path + 4, (wcslen(path + 4) + 1) * sizeof(wchar_t));
    }
}

/* Resolve symlinks and junctions to the final on-disk path. _fullpath and
 * GetFileAttributesW do not follow reparse points and are not safe for the
 * approved-root containment check. */
static int wv_final_path_windows(const wchar_t *path, wchar_t *out,
                                 size_t out_chars) {
    if (!path || !out || out_chars < 4) return -1;
    HANDLE handle = CreateFileW(
        path, 0, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
        NULL, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, NULL);
    if (handle == INVALID_HANDLE_VALUE) return -1;
    DWORD length = GetFinalPathNameByHandleW(
        handle, out, (DWORD) out_chars, FILE_NAME_NORMALIZED | VOLUME_NAME_DOS);
    CloseHandle(handle);
    if (length == 0 || (size_t) length >= out_chars) return -1;
    wv_strip_windows_final_prefix(out);
    return 0;
}
#endif

static int wv_realpath(const char *path, char *out, size_t out_len) {
    if (!path || !*path) return -1;
#if defined(_WIN32)
    wchar_t wide_path[32768];
    wchar_t resolved[32768];
    if (!wv_utf8_to_wide_path(path, wide_path, 32768)) return -1;
    if (wv_final_path_windows(wide_path, resolved, 32768) != 0) return -1;
    if (!wv_wide_to_utf8_path(resolved, out, out_len)) return -1;
#else
    char resolved[PATH_MAX];
    if (!realpath(path, resolved)) return -1;
    wv_copy(out, out_len, resolved);
#endif
    return 0;
}

static int wv_path_equal_or_child(const char *root, const char *candidate) {
    if (!root || !candidate) return 0;
#if defined(_WIN32)
    if (_stricmp(root, candidate) == 0) return 1;
#else
    if (strcmp(root, candidate) == 0) return 1;
#endif
    size_t root_len = strlen(root);
    size_t candidate_len = strlen(candidate);
    if (root_len == 0) return 0;
    char separator = root[root_len - 1];
    if (candidate_len < root_len) return 0;
#if defined(_WIN32)
    if (_strnicmp(root, candidate, root_len) != 0) return 0;
#else
    if (strncmp(root, candidate, root_len) != 0) return 0;
#endif
    if (separator == '/' || separator == '\\') return 1;
    if (candidate_len == root_len) return 0;
    return candidate[root_len] == '/' || candidate[root_len] == '\\';
}

int wv_test_path_within_root(const char *root, const char *candidate) {
    char resolved_root[WV_BRIDGE_MAX_PATH];
    char resolved_candidate[WV_BRIDGE_MAX_PATH];
    if (wv_realpath(root, resolved_root, sizeof(resolved_root)) != 0) return 0;
    if (wv_realpath(candidate, resolved_candidate,
                    sizeof(resolved_candidate)) != 0) {
        return 0;
    }
    return wv_path_equal_or_child(resolved_root, resolved_candidate);
}

static int wv_join_path(const char *root, const char *relative,
                        char *out, size_t out_len) {
    if (!root || !relative) return -1;
    if (relative[0] == '/' || relative[0] == '\\' ||
        (relative[0] && relative[1] == ':')) {
        snprintf(out, out_len, "%s", relative);
    } else {
        size_t root_len = strlen(root);
        const char *sep = (root_len > 0 && wv_is_sep(root[root_len - 1]))
            ? "" : (WV_PATH_SEP == '\\' ? "\\" : "/");
        snprintf(out, out_len, "%s%s%s", root, sep, relative);
    }
    return 0;
}

static int wv_resolve_existing(const char *root, const char *path,
                               char *out, size_t out_len, char *reason,
                               size_t reason_len) {
    char resolved_root[WV_BRIDGE_MAX_PATH];
    if (wv_realpath(root, resolved_root, sizeof(resolved_root)) != 0) {
        wv_set_error(reason, reason_len, "approved root is unavailable");
        return 0;
    }
    char candidate[WV_BRIDGE_MAX_PATH];
    if (wv_join_path(root, path, candidate, sizeof(candidate)) != 0) {
        wv_set_error(reason, reason_len, "path could not be joined");
        return 0;
    }
    char resolved[WV_BRIDGE_MAX_PATH];
    if (wv_realpath(candidate, resolved, sizeof(resolved)) != 0) {
        wv_set_error(reason, reason_len, "path does not exist");
        return 0;
    }
    if (!wv_path_equal_or_child(resolved_root, resolved)) {
        wv_set_error(reason, reason_len, "path escapes the approved root");
        return 0;
    }
    wv_copy(out, out_len, resolved);
    return 1;
}

static int wv_resolve_destination(const char *root, const char *filename,
                                  char *out, size_t out_len, char *reason,
                                  size_t reason_len) {
    if (!wv_test_safe_filename(filename)) {
        wv_set_error(reason, reason_len, "filename is unsafe");
        return 0;
    }
    char resolved_root[WV_BRIDGE_MAX_PATH];
    if (wv_realpath(root, resolved_root, sizeof(resolved_root)) != 0) {
        wv_set_error(reason, reason_len, "approved root is unavailable");
        return 0;
    }
    char destination[WV_BRIDGE_MAX_PATH];
    if (wv_join_path(resolved_root, filename, destination,
                     sizeof(destination)) != 0) {
        wv_set_error(reason, reason_len, "destination could not be joined");
        return 0;
    }
#if defined(_WIN32)
    wchar_t wide_destination[32768];
    if (!wv_utf8_to_wide_path(destination, wide_destination, 32768)) {
        wv_set_error(reason, reason_len, "destination path is invalid");
        return 0;
    }
    DWORD attributes = GetFileAttributesW(wide_destination);
    if (attributes != INVALID_FILE_ATTRIBUTES ||
        (GetLastError() != ERROR_FILE_NOT_FOUND &&
         GetLastError() != ERROR_PATH_NOT_FOUND)) {
        wv_set_error(reason, reason_len, "destination already exists");
        return 0;
    }
#else
    struct stat destination_stat;
    if (lstat(destination, &destination_stat) == 0) {
        wv_set_error(reason, reason_len, "destination already exists");
        return 0;
    }
    if (errno != ENOENT) {
        wv_set_error(reason, reason_len, "destination cannot be inspected");
        return 0;
    }
#endif
    char parent[WV_BRIDGE_MAX_PATH];
    wv_copy(parent, sizeof(parent), destination);
    char *slash = strrchr(parent, WV_PATH_SEP);
    if (!slash) {
        wv_set_error(reason, reason_len, "destination parent is invalid");
        return 0;
    }
    *slash = 0;
    char real_parent[WV_BRIDGE_MAX_PATH];
    if (wv_realpath(parent, real_parent, sizeof(real_parent)) != 0) {
        wv_set_error(reason, reason_len, "destination parent is unavailable");
        return 0;
    }
    if (!wv_path_equal_or_child(resolved_root, real_parent)) {
        wv_set_error(reason, reason_len, "destination escapes the approved root");
        return 0;
    }
    snprintf(out, out_len, "%s%c%s", real_parent, WV_PATH_SEP, filename);
    return 1;
}

int wv_bridge_resolve_file(wv_bridge *bridge, wv_resolve_kind kind,
                           const char *relative_or_absolute, char *out,
                           size_t out_len, char *reason, size_t reason_len) {
    if (reason && reason_len) reason[0] = 0;
    if (!bridge || !bridge->configured) {
        wv_set_error(reason, reason_len, "policy is not configured");
        return 0;
    }
    if (wv_has_dotdot(relative_or_absolute)) {
        wv_set_error(reason, reason_len, "path contains traversal");
        return 0;
    }
    const char *root = NULL;
    switch (kind) {
    case WV_RESOLVE_DOWNLOAD:
        root = bridge->download_root;
        break;
    case WV_RESOLVE_PRINT:
        root = bridge->print_root;
        break;
    case WV_RESOLVE_DROP:
        root = bridge->drop_root;
        break;
    case WV_RESOLVE_PROTOCOL:
        root = bridge->drop_root;
        break;
    }
    if (!root || !*root) {
        wv_set_error(reason, reason_len, "approved root is not configured");
        return 0;
    }
    if (kind == WV_RESOLVE_PROTOCOL) {
        return wv_resolve_existing(root, relative_or_absolute, out, out_len,
                                   reason, reason_len);
    }
    return wv_resolve_destination(root, relative_or_absolute, out, out_len,
                                  reason, reason_len);
}

int wv_bridge_protocol_root(wv_bridge *bridge, const char *scheme,
                            char *out, size_t out_len) {
    if (out && out_len) out[0] = 0;
    if (!bridge || !bridge->configured || !scheme) return 0;
    for (int i = 0; i < bridge->protocol_count; i++) {
        if (wv_ascii_equal(bridge->protocols[i].scheme, scheme)) {
            wv_copy(out, out_len, bridge->protocols[i].root);
            return 1;
        }
    }
    return 0;
}

int wv_bridge_protocol_scheme_at(const wv_bridge *bridge, int index,
                                 char *out, size_t out_len) {
    if (out && out_len) out[0] = 0;
    if (!bridge || index < 0 || index >= bridge->protocol_count) return 0;
    wv_copy(out, out_len, bridge->protocols[index].scheme);
    return 1;
}

int wv_bridge_protocol_count(const wv_bridge *bridge) {
    return bridge ? bridge->protocol_count : 0;
}

int wv_bridge_resolve_protocol_path(wv_bridge *bridge, const char *scheme,
                                    const char *url_path, char *out,
                                    size_t out_len, char *reason,
                                    size_t reason_len) {
    if (reason && reason_len) reason[0] = 0;
    char root[WV_BRIDGE_MAX_PATH];
    if (!wv_bridge_protocol_root(bridge, scheme, root, sizeof(root))) {
        wv_set_error(reason, reason_len, "protocol scheme is not allowlisted");
        return 0;
    }
    char decoded[WV_BRIDGE_MAX_PATH];
    if (wv_percent_decode(url_path ? url_path : "", decoded,
                          sizeof(decoded)) != 0) {
        wv_set_error(reason, reason_len, "protocol path is malformed");
        return 0;
    }
    if (decoded[0] == '/') {
        memmove(decoded, decoded + 1, strlen(decoded));
    }
    if (wv_has_dotdot(decoded)) {
        wv_set_error(reason, reason_len, "protocol path contains traversal");
        return 0;
    }
    return wv_resolve_existing(root, decoded, out, out_len, reason, reason_len);
}

long long wv_bridge_max_download_bytes(const wv_bridge *bridge) {
    return bridge ? bridge->max_download_bytes : 0;
}

/* ---------- configuration ---------- */

static int wv_config_string(const wv_json *json, int object, const char *key,
                            char *out, size_t out_len, int required) {
    const char *text = NULL;
    if (wv_json_get_string(json, object, key, &text) != 0) return required ? -1 : 0;
    if (!text || !*text) return required ? -1 : 0;
    wv_copy(out, out_len, text);
    return 1;
}

static int wv_config_array_strings(const wv_json *json, int array,
                                   char list[][256], int *count, int max,
                                   int lowercase, const char *default_value) {
    if (array < 0) {
        if (default_value) {
            snprintf(list[0], 256, "%s", default_value);
            *count = 1;
        }
        return 0;
    }
    if (json->nodes[array].type != WV_JSON_ARRAY) return -1;
    int child = json->nodes[array].first_child;
    while (child >= 0) {
        const char *text = wv_json_string_value(json, child);
        if (!text || !*text || *count >= max) return -1;
        snprintf(list[*count], 256, "%s", text);
        if (lowercase) wv_lower_ascii(list[*count]);
        (*count)++;
        child = json->nodes[child].next;
    }
    return 0;
}

static int wv_config_schemes(const wv_json *json, int array,
                             char list[][32], int *count, int max,
                             const char *default_value) {
    if (array < 0) {
        if (default_value) {
            snprintf(list[0], 32, "%s", default_value);
            *count = 1;
        }
        return 0;
    }
    if (json->nodes[array].type != WV_JSON_ARRAY) return -1;
    int child = json->nodes[array].first_child;
    while (child >= 0) {
        const char *text = wv_json_string_value(json, child);
        if (!text || !*text || strlen(text) >= 32 || *count >= max) return -1;
        snprintf(list[*count], 32, "%s", text);
        wv_lower_ascii(list[*count]);
        (*count)++;
        child = json->nodes[child].next;
    }
    return 0;
}

int wv_bridge_configure(wv_bridge *bridge, const char *json,
                        char *error, size_t error_len) {
    if (error && error_len) error[0] = 0;
    if (!bridge || !json) {
        wv_set_error(error, error_len, "policy JSON is missing");
        return 0;
    }
    wv_json parsed;
    int root = wv_json_parse(&parsed, json, strlen(json));
    if (root < 0 || parsed.nodes[root].type != WV_JSON_OBJECT) {
        char message[256];
        snprintf(message, sizeof(message), "policy JSON is invalid: %s",
                 parsed.error[0] ? parsed.error : "expected object");
        wv_set_error(error, error_len, message);
        wv_copy(bridge->config_error, sizeof(bridge->config_error), message);
        return 0;
    }

    wv_bridge *fresh = (wv_bridge *) calloc(1, sizeof(wv_bridge));
    if (!fresh) {
        wv_set_error(error, error_len, "out of memory");
        wv_copy(bridge->config_error, sizeof(bridge->config_error),
                "out of memory");
        return 0;
    }
    fresh->max_message = NAXUI_SCHEMA_MAX_MESSAGE_BYTES;
    fresh->external_open = 0;
    fresh->max_download_bytes = 0;
    fresh->request_count = 0;
    snprintf(fresh->platform, sizeof(fresh->platform), "%s",
             bridge->platform[0] ? bridge->platform : "unknown");

    int navigation = wv_json_get(&parsed, root, "navigation");
    if (navigation >= 0) {
        int schemes = wv_json_get(&parsed, navigation, "schemes");
        int origins = wv_json_get(&parsed, navigation, "origins");
        if (wv_config_schemes(&parsed, schemes, fresh->nav_schemes,
                              &fresh->nav_scheme_count,
                              WV_BRIDGE_MAX_SCHEMES, NULL) != 0 ||
            wv_config_array_strings(&parsed, origins, fresh->nav_origins,
                                    &fresh->nav_origin_count,
                                    WV_BRIDGE_MAX_ORIGINS, 1, NULL) != 0) {
            wv_set_error(error, error_len, "navigation policy is invalid");
            free(fresh);
            return 0;
        }
        for (int i = 0; i < fresh->nav_origin_count; i++) {
            char scheme[32];
            char origin[256];
            if (wv_test_parse_origin(fresh->nav_origins[i], scheme,
                                     sizeof(scheme), origin,
                                     sizeof(origin)) != 0 ||
                !origin[0]) {
                wv_set_error(error, error_len,
                             "navigation origin is not an absolute origin");
                free(fresh);
                return 0;
            }
            wv_copy(fresh->nav_origins[i], sizeof(fresh->nav_origins[i]),
                    origin);
        }
    }

    int external = wv_json_get(&parsed, root, "external");
    if (external >= 0) {
        int open_value = wv_json_get(&parsed, external, "open");
        if (open_value >= 0 && parsed.nodes[open_value].type == WV_JSON_BOOL) {
            fresh->external_open = parsed.nodes[open_value].boolean;
        }
        int schemes = wv_json_get(&parsed, external, "schemes");
        if (wv_config_schemes(&parsed, schemes, fresh->external_schemes,
                              &fresh->external_scheme_count,
                              WV_BRIDGE_MAX_SCHEMES, NULL) != 0) {
            wv_set_error(error, error_len, "external policy is invalid");
            free(fresh);
            return 0;
        }
    }

    int downloads = wv_json_get(&parsed, root, "downloads");
    if (downloads >= 0) {
        int root_value = wv_config_string(
            &parsed, downloads, "root", fresh->download_root,
            sizeof(fresh->download_root), 0);
        if (root_value < 0 ||
            (root_value > 0 && !wv_path_is_absolute(fresh->download_root))) {
            wv_set_error(error, error_len, "download root is invalid");
            free(fresh);
            return 0;
        }
        int origins = wv_json_get(&parsed, downloads, "origins");
        if (wv_config_array_strings(&parsed, origins,
                                    fresh->download_origins,
                                    &fresh->download_origin_count,
                                    WV_BRIDGE_MAX_ORIGINS, 1, NULL) != 0) {
            wv_set_error(error, error_len,
                         "download origins must be an array");
            free(fresh);
            return 0;
        }
        for (int i = 0; i < fresh->download_origin_count; i++) {
            char scheme[32];
            char origin[256];
            if (wv_test_parse_origin(fresh->download_origins[i], scheme,
                                     sizeof(scheme), origin,
                                     sizeof(origin)) != 0 ||
                !origin[0] ||
                !(strcmp(scheme, "http") == 0 ||
                  strcmp(scheme, "https") == 0)) {
                wv_set_error(error, error_len,
                             "download origin must be an absolute http(s) origin");
                free(fresh);
                return 0;
            }
            wv_copy(fresh->download_origins[i],
                    sizeof(fresh->download_origins[i]), origin);
        }
        int max_bytes = wv_json_get(&parsed, downloads, "maxBytes");
        if (max_bytes >= 0) {
            if (parsed.nodes[max_bytes].type != WV_JSON_NUMBER ||
                parsed.nodes[max_bytes].number < 1 ||
                parsed.nodes[max_bytes].number > 9.0e18) {
                wv_set_error(error, error_len, "download maxBytes is invalid");
                free(fresh);
                return 0;
            }
            fresh->max_download_bytes = (long long) parsed.nodes[max_bytes].number;
        }
    }

    int print = wv_json_get(&parsed, root, "print");
    if (print >= 0) {
        int root_value = wv_config_string(
            &parsed, print, "root", fresh->print_root,
            sizeof(fresh->print_root), 0);
        if (root_value < 0 ||
            (root_value > 0 && !wv_path_is_absolute(fresh->print_root))) {
            wv_set_error(error, error_len, "print root is invalid");
            free(fresh);
            return 0;
        }
    }

    int drops = wv_json_get(&parsed, root, "drops");
    if (drops >= 0) {
        int root_value = wv_config_string(
            &parsed, drops, "root", fresh->drop_root,
            sizeof(fresh->drop_root), 0);
        if (root_value < 0 ||
            (root_value > 0 && !wv_path_is_absolute(fresh->drop_root))) {
            wv_set_error(error, error_len, "drop root is invalid");
            free(fresh);
            return 0;
        }
    }

    int protocols = wv_json_get(&parsed, root, "protocols");
    if (protocols >= 0) {
        if (parsed.nodes[protocols].type != WV_JSON_ARRAY) {
            wv_set_error(error, error_len, "protocols must be an array");
            free(fresh);
            return 0;
        }
        int child = parsed.nodes[protocols].first_child;
        while (child >= 0) {
            if (fresh->protocol_count >= WV_BRIDGE_MAX_PROTOCOLS) {
                wv_set_error(error, error_len, "too many protocol entries");
                free(fresh);
                return 0;
            }
            const char *scheme = NULL;
            const char *protocol_root = NULL;
            if (parsed.nodes[child].type != WV_JSON_OBJECT ||
                wv_json_get_string(&parsed, child, "scheme", &scheme) != 0 ||
                wv_json_get_string(&parsed, child, "root", &protocol_root) != 0 ||
                !scheme || !protocol_root || !*protocol_root ||
                strlen(scheme) >= 64 || !wv_valid_custom_scheme(scheme) ||
                !wv_path_is_absolute(protocol_root)) {
                wv_set_error(error, error_len, "protocol entry is invalid");
                free(fresh);
                return 0;
            }
            int duplicate = 0;
            for (int i = 0; i < fresh->protocol_count; i++) {
                if (wv_ascii_equal(fresh->protocols[i].scheme, scheme)) {
                    duplicate = 1;
                    break;
                }
            }
            if (duplicate) {
                wv_set_error(error, error_len,
                             "protocol scheme is configured more than once");
                free(fresh);
                return 0;
            }
            snprintf(fresh->protocols[fresh->protocol_count].scheme, 64,
                     "%s", scheme);
            wv_lower_ascii(fresh->protocols[fresh->protocol_count].scheme);
            wv_copy(fresh->protocols[fresh->protocol_count].root,
                    sizeof(fresh->protocols[fresh->protocol_count].root),
                    protocol_root);
            fresh->protocol_count++;
            child = parsed.nodes[child].next;
        }
    }

    int permissions = wv_json_get(&parsed, root, "permissions");
    if (permissions >= 0) {
        if (parsed.nodes[permissions].type != WV_JSON_OBJECT) {
            wv_set_error(error, error_len, "permissions must be an object");
            free(fresh);
            return 0;
        }
        int child = parsed.nodes[permissions].first_child;
        while (child >= 0) {
            const char *name = parsed.nodes[child].key;
            const char *value = wv_json_string_value(&parsed, child);
            if (!name || !value || !wv_permission_supported(name) ||
                !(strcmp(value, "allow") == 0 || strcmp(value, "deny") == 0) ||
                fresh->permission_count >= WV_BRIDGE_MAX_PERMISSIONS) {
                wv_set_error(error, error_len, "permission policy is invalid");
                free(fresh);
                return 0;
            }
            snprintf(fresh->permissions[fresh->permission_count].name,
                     sizeof(fresh->permissions[fresh->permission_count].name),
                     "%s", name);
            fresh->permissions[fresh->permission_count].allow =
                strcmp(value, "allow") == 0 ? 1 : 0;
            fresh->permission_count++;
            child = parsed.nodes[child].next;
        }
    }

    int bridge_config = wv_json_get(&parsed, root, "bridge");
    if (bridge_config >= 0) {
        int max_message = wv_json_get(&parsed, bridge_config, "maxMessageBytes");
        if (max_message >= 0) {
            if (parsed.nodes[max_message].type != WV_JSON_NUMBER ||
                parsed.nodes[max_message].number < 1024 ||
                parsed.nodes[max_message].number >
                    NAXUI_SCHEMA_MAX_MESSAGE_BYTES) {
                wv_set_error(error, error_len,
                             "bridge.maxMessageBytes is outside 1024..65536");
                free(fresh);
                return 0;
            }
            fresh->max_message = (size_t) parsed.nodes[max_message].number;
        }
    }

    fresh->configured = 1;
    wv_copy(bridge->platform, sizeof(bridge->platform),
            fresh->platform[0] ? fresh->platform : "unknown");
    bridge->configured = fresh->configured;
    bridge->max_message = fresh->max_message;
    bridge->external_open = fresh->external_open;
    bridge->nav_scheme_count = fresh->nav_scheme_count;
    memcpy(bridge->nav_schemes, fresh->nav_schemes,
           sizeof(bridge->nav_schemes));
    bridge->nav_origin_count = fresh->nav_origin_count;
    memcpy(bridge->nav_origins, fresh->nav_origins,
           sizeof(bridge->nav_origins));
    bridge->external_scheme_count = fresh->external_scheme_count;
    memcpy(bridge->external_schemes, fresh->external_schemes,
           sizeof(bridge->external_schemes));
    wv_copy(bridge->download_root, sizeof(bridge->download_root),
            fresh->download_root);
    bridge->download_origin_count = fresh->download_origin_count;
    memcpy(bridge->download_origins, fresh->download_origins,
           sizeof(bridge->download_origins));
    bridge->max_download_bytes = fresh->max_download_bytes;
    wv_copy(bridge->print_root, sizeof(bridge->print_root), fresh->print_root);
    wv_copy(bridge->drop_root, sizeof(bridge->drop_root), fresh->drop_root);
    bridge->protocol_count = fresh->protocol_count;
    memcpy(bridge->protocols, fresh->protocols, sizeof(bridge->protocols));
    bridge->permission_count = fresh->permission_count;
    memcpy(bridge->permissions, fresh->permissions,
           sizeof(bridge->permissions));
    bridge->config_error[0] = 0;
    free(fresh);
    return 1;
}

int wv_bridge_configured(const wv_bridge *bridge) {
    return bridge && bridge->configured ? 1 : 0;
}

const char *wv_bridge_config_error(const wv_bridge *bridge) {
    return bridge ? bridge->config_error : "";
}

void wv_bridge_set_platform(wv_bridge *bridge, const char *platform) {
    if (!bridge) return;
    wv_copy(bridge->platform, sizeof(bridge->platform), platform);
}

/* ---------- envelope handling ---------- */

static int wv_queue_response_ok(wv_bridge *bridge, const char *id,
                                const char *result_json) {
    char message[NAXUI_SCHEMA_MAX_MESSAGE_BYTES];
    wv_writer writer = {message, sizeof(message), 0, 0};
    wv_write_cstr(&writer, "{\"naxui\":1,\"kind\":\"response\",\"id\":");
    wv_write_json_string(&writer, id);
    wv_write_cstr(&writer, ",\"ok\":true,\"result\":");
    wv_write_cstr(&writer, result_json && *result_json ? result_json : "{}");
    wv_write_cstr(&writer, "}");
    if (writer.failed) return -1;
    return wv_queue_push(&bridge->outbound, message, writer.len);
}

static int wv_queue_response_error(wv_bridge *bridge, const char *id,
                                   const char *code, const char *message_text) {
    char message[NAXUI_SCHEMA_MAX_MESSAGE_BYTES];
    wv_writer writer = {message, sizeof(message), 0, 0};
    wv_write_cstr(&writer, "{\"naxui\":1,\"kind\":\"response\",\"id\":");
    wv_write_json_string(&writer, id);
    wv_write_cstr(&writer, ",\"ok\":false,\"error\":{\"code\":");
    wv_write_json_string(&writer, code ? code : "NATIVE_ERROR");
    wv_write_cstr(&writer, ",\"message\":");
    wv_write_json_string(&writer, message_text ? message_text : "request failed");
    wv_write_cstr(&writer, "}}");
    if (writer.failed) return -1;
    return wv_queue_push(&bridge->outbound, message, writer.len);
}

static int wv_queue_error_event(wv_bridge *bridge, const char *code,
                                const char *message_text) {
    char payload[1024];
    wv_writer payload_writer = {payload, sizeof(payload), 0, 0};
    wv_write_cstr(&payload_writer, "{\"code\":");
    wv_write_json_string(&payload_writer, code ? code : "BRIDGE_ERROR");
    wv_write_cstr(&payload_writer, ",\"message\":");
    wv_write_json_string(&payload_writer, message_text ? message_text : "");
    wv_write_cstr(&payload_writer, "}");
    if (payload_writer.failed) return -1;
    char outbound[2048];
    wv_writer writer = {outbound, sizeof(outbound), 0, 0};
    wv_write_cstr(&writer, "{\"naxui\":1,\"kind\":\"event\",\"event\":"
                           "\"bridge.error\",\"payload\":");
    wv_write_cstr(&writer, payload);
    wv_write_cstr(&writer, "}");
    if (writer.failed) return -1;
    return wv_queue_push(&bridge->outbound, outbound, writer.len);
}

static int wv_queue_typed_event(wv_bridge *bridge, const char *event,
                                const char *payload_json, int page) {
    char message[NAXUI_SCHEMA_MAX_MESSAGE_BYTES];
    wv_writer writer = {message, sizeof(message), 0, 0};
    wv_write_cstr(&writer, "{\"naxui\":1,\"kind\":\"event\",\"event\":");
    wv_write_json_string(&writer, event);
    wv_write_cstr(&writer, ",\"payload\":");
    wv_write_cstr(&writer, payload_json && *payload_json ? payload_json : "{}");
    wv_write_cstr(&writer, "}");
    if (writer.failed) return -1;
    if (page) return wv_queue_push(&bridge->outbound, message, writer.len);
    return wv_queue_push(&bridge->native_events, message, writer.len);
}

static int wv_request_native_event(wv_bridge *bridge, const char *event,
                                   const char *payload_json) {
    if (!wv_name_in_64(event, bridge->native_subs, bridge->native_sub_count)) {
        return 0;
    }
    return wv_queue_typed_event(bridge, event, payload_json, 0) == 0 ? 1 : 0;
}

static int wv_request_page_event(wv_bridge *bridge, const char *event,
                                 const char *payload_json) {
    if (!wv_name_in_64(event, bridge->page_subs, bridge->page_sub_count)) {
        return 0;
    }
    return wv_queue_typed_event(bridge, event, payload_json, 1) == 0 ? 1 : 0;
}

int wv_bridge_subscribe_native(wv_bridge *bridge, const char *event) {
    if (!bridge || !wv_schema_event_known(event)) return 0;
    if (wv_name_in_64(event, bridge->native_subs, bridge->native_sub_count)) {
        return 1;
    }
    if (bridge->native_sub_count >= WV_BRIDGE_MAX_SUBS) return 0;
    snprintf(bridge->native_subs[bridge->native_sub_count++], 64, "%s", event);
    return 1;
}

int wv_bridge_unsubscribe_native(wv_bridge *bridge, const char *event) {
    if (!bridge || !event) return 0;
    for (int i = 0; i < bridge->native_sub_count; i++) {
        if (strcmp(bridge->native_subs[i], event) == 0) {
            for (int j = i + 1; j < bridge->native_sub_count; j++) {
                memmove(bridge->native_subs[j - 1],
                        bridge->native_subs[j],
                        sizeof(bridge->native_subs[0]));
            }
            bridge->native_sub_count--;
            memset(bridge->native_subs[bridge->native_sub_count], 0,
                   sizeof(bridge->native_subs[0]));
            return 1;
        }
    }
    return 0;
}

int wv_bridge_subscribe_page(wv_bridge *bridge, const char *event) {
    if (!bridge || !wv_schema_event_known(event)) return 0;
    if (wv_name_in_64(event, bridge->page_subs, bridge->page_sub_count)) {
        return 1;
    }
    if (bridge->page_sub_count >= WV_BRIDGE_MAX_SUBS) return 0;
    snprintf(bridge->page_subs[bridge->page_sub_count++], 64, "%s", event);
    return 1;
}

int wv_bridge_unsubscribe_page(wv_bridge *bridge, const char *event) {
    if (!bridge || !event) return 0;
    for (int i = 0; i < bridge->page_sub_count; i++) {
        if (strcmp(bridge->page_subs[i], event) == 0) {
            for (int j = i + 1; j < bridge->page_sub_count; j++) {
                memmove(bridge->page_subs[j - 1],
                        bridge->page_subs[j],
                        sizeof(bridge->page_subs[0]));
            }
            bridge->page_sub_count--;
            memset(bridge->page_subs[bridge->page_sub_count], 0,
                   sizeof(bridge->page_subs[0]));
            return 1;
        }
    }
    return 0;
}

static int wv_process_drop_payload(wv_bridge *bridge, const char *payload,
                                   char *accepted_json, size_t accepted_len,
                                   char *reason, size_t reason_len) {
    if (!bridge->configured || !bridge->drop_root[0]) {
        wv_set_error(reason, reason_len, "drop root is not configured");
        return 0;
    }
    wv_json parsed;
    int root = wv_json_parse(&parsed, payload ? payload : "{}",
                             payload ? strlen(payload) : 2);
    if (root < 0 || parsed.nodes[root].type != WV_JSON_OBJECT) {
        wv_set_error(reason, reason_len, "drop payload is invalid");
        return 0;
    }
    int paths = wv_json_get(&parsed, root, "paths");
    if (paths < 0 || parsed.nodes[paths].type != WV_JSON_ARRAY) {
        wv_set_error(reason, reason_len, "paths must be an array");
        return 0;
    }
    char checked[64][WV_BRIDGE_MAX_PATH];
    int count = 0;
    int child = parsed.nodes[paths].first_child;
    while (child >= 0) {
        const char *path = wv_json_string_value(&parsed, child);
        if (!path || !*path || count >= 64) {
            wv_set_error(reason, reason_len, "drop path is invalid");
            return 0;
        }
        char resolved[WV_BRIDGE_MAX_PATH];
        if (!wv_resolve_existing(bridge->drop_root, path, resolved,
                                 sizeof(resolved), reason, reason_len)) {
            return 0;
        }
        wv_copy(checked[count], sizeof(checked[count]), resolved);
        count++;
        child = parsed.nodes[child].next;
    }
    if (count == 0) {
        wv_set_error(reason, reason_len, "no dropped paths were supplied");
        return 0;
    }
    wv_writer writer = {accepted_json, accepted_len, 0, 0};
    wv_write_cstr(&writer, "{\"accepted\":[");
    for (int i = 0; i < count; i++) {
        if (i) wv_write_cstr(&writer, ",");
        wv_write_json_string(&writer, checked[i]);
    }
    wv_write_cstr(&writer, "],\"paths\":[");
    for (int i = 0; i < count; i++) {
        if (i) wv_write_cstr(&writer, ",");
        wv_write_json_string(&writer, checked[i]);
    }
    char count_text[32];
    snprintf(count_text, sizeof(count_text), "],\"count\":%d}", count);
    wv_write_cstr(&writer, count_text);
    if (writer.failed) {
        wv_set_error(reason, reason_len, "drop result exceeds queue limits");
        return 0;
    }
    return 1;
}

static int wv_validate_native_request(wv_bridge *bridge, const char *method,
                                      const char *payload, char *code,
                                      size_t code_len, char *message,
                                      size_t message_len) {
    char value[WV_BRIDGE_MAX_PATH] = "";
    char reason[WV_BRIDGE_MAX_REASON] = "";
    if (strcmp(method, "navigation.navigate") == 0) {
        if (!wv_bridge_get_string_field(payload, "url", value,
                                        sizeof(value))) {
            wv_copy(code, code_len, "INVALID_PARAMS");
            wv_copy(message, message_len,
                    "navigation.navigate requires a string url");
            return 1;
        }
        if (!wv_bridge_check_url(bridge, value, WV_URL_NAVIGATION, reason,
                                 sizeof(reason))) {
            wv_copy(code, code_len, "NAVIGATION_DENIED");
            wv_copy(message, message_len, reason);
            return 1;
        }
        return 0;
    }
    if (strcmp(method, "download.start") == 0) {
        if (!wv_bridge_get_string_field(payload, "url", value,
                                        sizeof(value))) {
            wv_copy(code, code_len, "INVALID_PARAMS");
            wv_copy(message, message_len,
                    "download.start requires a string url");
            return 1;
        }
        if (!wv_bridge_check_download_url(bridge, value, reason,
                                          sizeof(reason))) {
            wv_copy(code, code_len, "DOWNLOAD_ORIGIN_DENIED");
            wv_copy(message, message_len, reason);
            return 1;
        }
        if (!wv_bridge_get_string_field(payload, "filename", value,
                                        sizeof(value))) {
            wv_copy(code, code_len, "INVALID_PARAMS");
            wv_copy(message, message_len,
                    "download.start requires a string filename");
            return 1;
        }
        char destination[WV_BRIDGE_MAX_PATH] = "";
        if (!wv_bridge_resolve_file(bridge, WV_RESOLVE_DOWNLOAD, value,
                                    destination, sizeof(destination),
                                    reason, sizeof(reason))) {
            wv_copy(code, code_len, "DOWNLOAD_REJECTED");
            wv_copy(message, message_len, reason);
            return 1;
        }
        return 0;
    }
    if (strcmp(method, "print.pdf") == 0) {
        if (!wv_bridge_get_string_field(payload, "filename", value,
                                        sizeof(value))) {
            wv_copy(code, code_len, "INVALID_PARAMS");
            wv_copy(message, message_len,
                    "print.pdf requires a string filename");
            return 1;
        }
        char destination[WV_BRIDGE_MAX_PATH] = "";
        if (!wv_bridge_resolve_file(bridge, WV_RESOLVE_PRINT, value,
                                    destination, sizeof(destination),
                                    reason, sizeof(reason))) {
            wv_copy(code, code_len, "PRINT_REJECTED");
            wv_copy(message, message_len, reason);
            return 1;
        }
        return 0;
    }
    if (strcmp(method, "print.dialog") == 0) {
        if (!bridge->print_root[0]) {
            wv_copy(code, code_len, "POLICY_REQUIRED");
            wv_copy(message, message_len,
                    "print policy is not configured");
            return 1;
        }
        return 0;
    }
    if (strcmp(method, "protocol.register") == 0) {
        char scheme[64] = "";
        char root[WV_BRIDGE_MAX_PATH] = "";
        char configured_root[WV_BRIDGE_MAX_PATH] = "";
        if (!wv_bridge_get_string_field(payload, "scheme", scheme,
                                        sizeof(scheme)) ||
            !wv_bridge_get_string_field(payload, "root", root,
                                        sizeof(root)) ||
            !wv_bridge_protocol_root(bridge, scheme, configured_root,
                                     sizeof(configured_root)) ||
            strcmp(configured_root, root) != 0) {
            wv_copy(code, code_len, "POLICY_REJECTED");
            wv_copy(message, message_len,
                    "protocol scheme/root is not in the construction policy");
            return 1;
        }
        return 0;
    }
    return 0;
}

int wv_bridge_process_drop_request(wv_bridge *bridge, const char *id,
                                   const char *payload, char *error,
                                   size_t error_len) {
    char accepted[NAXUI_SCHEMA_MAX_MESSAGE_BYTES];
    char reason[WV_BRIDGE_MAX_REASON] = "";
    if (!wv_process_drop_payload(bridge, payload, accepted, sizeof(accepted),
                                 reason, sizeof(reason))) {
        wv_set_error(error, error_len, reason);
        return wv_bridge_respond_error(bridge, id, "PATH_REJECTED", reason);
    }
    if (wv_complete_request(bridge, id) != 0) {
        wv_set_error(error, error_len, "request is not pending");
        return -2;
    }
    wv_bridge_emit_native_event(bridge, "files.dropped", accepted);
    wv_bridge_emit(bridge, "files.dropped", accepted);
    wv_queue_response_ok(bridge, id, accepted);
    return 0;
}

int wv_bridge_deliver_drop_paths(wv_bridge *bridge, const char *paths_json) {
    if (!bridge || !paths_json) return 0;
    char accepted[NAXUI_SCHEMA_MAX_MESSAGE_BYTES];
    char reason[WV_BRIDGE_MAX_REASON] = "";
    if (!wv_process_drop_payload(bridge, paths_json, accepted, sizeof(accepted),
                                 reason, sizeof(reason))) {
        wv_bridge_error(bridge, reason);
        wv_queue_error_event(bridge, "PATH_REJECTED", reason);
        return 0;
    }
    wv_bridge_emit_native_event(bridge, "files.dropped", accepted);
    wv_bridge_emit(bridge, "files.dropped", accepted);
    return 1;
}

wv_receive_result wv_bridge_receive(wv_bridge *bridge, const char *text,
                                    size_t len, char *error,
                                    size_t error_len) {
    if (error && error_len) error[0] = 0;
    if (!bridge || !text) return WV_RECEIVE_REJECTED;
    size_t effective_max = bridge->max_message
        ? bridge->max_message : NAXUI_SCHEMA_MAX_MESSAGE_BYTES;
    if (len > effective_max) {
        wv_set_error(error, error_len, "message exceeds configured maximum");
        wv_queue_error_event(bridge, "MESSAGE_TOO_LARGE",
                             "message exceeds configured maximum");
        return WV_RECEIVE_REJECTED;
    }
    if (!strstr(text, "\"naxui\"")) {
        return WV_RECEIVE_LEGACY;
    }
    wv_json parsed;
    int root = wv_json_parse(&parsed, text, len);
    if (root < 0 || parsed.nodes[root].type != WV_JSON_OBJECT) {
        if (text[0] != '{') return WV_RECEIVE_LEGACY;
        wv_set_error(error, error_len, "typed envelope is invalid JSON");
        wv_queue_error_event(bridge, "INVALID_ENVELOPE",
                             parsed.error[0] ? parsed.error : "invalid JSON");
        return WV_RECEIVE_REJECTED;
    }
    int naxui = wv_json_get(&parsed, root, "naxui");
    const char *kind = NULL;
    if (naxui < 0 || parsed.nodes[naxui].type != WV_JSON_NUMBER ||
        (int) parsed.nodes[naxui].number != NAXUI_SCHEMA_PROTOCOL_VERSION ||
        wv_json_get_string(&parsed, root, "kind", &kind) != 0) {
        wv_set_error(error, error_len,
                     "typed envelope protocol version or kind is invalid");
        wv_queue_error_event(bridge, "INVALID_PROTOCOL",
                             "naxui protocol version and kind are required");
        return WV_RECEIVE_REJECTED;
    }

    if (strcmp(kind, "request") == 0) {
        const char *id = NULL;
        const char *method = NULL;
        if (wv_json_get_string(&parsed, root, "id", &id) != 0 ||
            !wv_valid_id(id)) {
            wv_set_error(error, error_len, "request id is invalid");
            wv_queue_error_event(bridge, "INVALID_ID",
                                 "request id must match [A-Za-z0-9._:-]{1,64}");
            return WV_RECEIVE_REJECTED;
        }
        if (wv_json_get_string(&parsed, root, "method", &method) != 0 ||
            !method || strlen(method) > WV_BRIDGE_MAX_NAME) {
            wv_set_error(error, error_len, "request method is invalid");
            wv_queue_response_error(bridge, id, "INVALID_METHOD",
                                    "request method is missing or too long");
            return WV_RECEIVE_REJECTED;
        }
        int handler = wv_schema_method_handler(method);
        if (handler == WV_SCHEMA_HANDLER_UNKNOWN) {
            wv_set_error(error, error_len, "unknown request method");
            wv_queue_response_error(bridge, id, "UNKNOWN_METHOD",
                                    "method is not present in the generated schema");
            return WV_RECEIVE_REJECTED;
        }
        if (!wv_add_request(bridge, id)) {
            wv_set_error(error, error_len, "duplicate request id");
            // Do not answer with the reused id: that response would be
            // indistinguishable from the still-pending original request.
            wv_queue_error_event(bridge, "DUPLICATE_REQUEST",
                                 "request id is pending or recently completed");
            return WV_RECEIVE_REJECTED;
        }
        int payload_node = wv_json_get(&parsed, root, "payload");
        const char *payload_start = "{}";
        size_t payload_len = 2;
        if (payload_node >= 0) {
            if (parsed.nodes[payload_node].type != WV_JSON_OBJECT) {
                wv_complete_request(bridge, id);
                wv_queue_response_error(bridge, id, "INVALID_PAYLOAD",
                                        "request payload must be a JSON object");
                return WV_RECEIVE_REJECTED;
            }
            payload_start = parsed.nodes[payload_node].raw_start;
            payload_len = (size_t) (parsed.nodes[payload_node].raw_end -
                                    parsed.nodes[payload_node].raw_start);
        }
        if (payload_len >= NAXUI_SCHEMA_MAX_MESSAGE_BYTES) {
            wv_complete_request(bridge, id);
            wv_queue_response_error(bridge, id, "PAYLOAD_TOO_LARGE",
                                    "request payload is too large");
            return WV_RECEIVE_REJECTED;
        }
        char payload[NAXUI_SCHEMA_MAX_MESSAGE_BYTES];
        memcpy(payload, payload_start, payload_len);
        payload[payload_len] = 0;

        if (handler == WV_SCHEMA_HANDLER_SHARED) {
            if (strcmp(method, "bridge.info") == 0) {
                char result[8192];
                wv_writer writer = {result, sizeof(result), 0, 0};
                wv_write_cstr(&writer,
                    "{\"protocolVersion\":1,\"methods\":[");
                for (int i = 0; i < NAXUI_SCHEMA_METHOD_COUNT; i++) {
                    if (i) wv_write_cstr(&writer, ",");
                    wv_write_json_string(&writer, NAXUI_SCHEMA_METHODS[i]);
                }
                wv_write_cstr(&writer, "],\"events\":[");
                for (int i = 0; i < NAXUI_SCHEMA_EVENT_COUNT; i++) {
                    if (i) wv_write_cstr(&writer, ",");
                    wv_write_json_string(&writer, NAXUI_SCHEMA_EVENTS[i]);
                }
                wv_write_cstr(&writer, "]}");
                if (writer.failed) {
                    wv_queue_response_error(bridge, id, "RESULT_TOO_LARGE",
                                            "bridge.info result is too large");
                    return WV_RECEIVE_REJECTED;
                }
                wv_complete_request(bridge, id);
                wv_queue_response_ok(bridge, id, result);
                return WV_RECEIVE_REQUEST;
            }
            if (strcmp(method, "host.echo") == 0) {
                wv_json payload_json;
                int payload_root = wv_json_parse(&payload_json, payload,
                                                 payload_len);
                const char *text_value = NULL;
                if (payload_root < 0 ||
                    wv_json_get_string(&payload_json, payload_root, "text",
                                       &text_value) != 0) {
                    wv_complete_request(bridge, id);
                    wv_queue_response_error(bridge, id, "INVALID_PARAMS",
                                            "host.echo requires a string text");
                    return WV_RECEIVE_REJECTED;
                }
                char result[NAXUI_SCHEMA_MAX_MESSAGE_BYTES];
                wv_writer writer = {result, sizeof(result), 0, 0};
                wv_write_cstr(&writer, "{\"text\":");
                wv_write_json_string(&writer, text_value);
                wv_write_cstr(&writer, "}");
                if (writer.failed) {
                    wv_complete_request(bridge, id);
                    wv_queue_response_error(bridge, id, "RESULT_TOO_LARGE",
                                            "echo result is too large");
                    return WV_RECEIVE_REJECTED;
                }
                wv_complete_request(bridge, id);
                wv_queue_response_ok(bridge, id, result);
                return WV_RECEIVE_REQUEST;
            }
            if (strcmp(method, "events.subscribe") == 0 ||
                strcmp(method, "events.unsubscribe") == 0) {
                wv_json payload_json;
                int payload_root = wv_json_parse(&payload_json, payload,
                                                 payload_len);
                const char *event = NULL;
                if (payload_root < 0 ||
                    wv_json_get_string(&payload_json, payload_root, "event",
                                       &event) != 0 ||
                    !wv_schema_event_known(event)) {
                    wv_complete_request(bridge, id);
                    wv_queue_response_error(bridge, id, "UNKNOWN_EVENT",
                                            "event is not present in the schema");
                    return WV_RECEIVE_REJECTED;
                }
                int subscribed = strcmp(method, "events.subscribe") == 0
                    ? wv_bridge_subscribe_page(bridge, event)
                    : wv_bridge_unsubscribe_page(bridge, event);
                char result[128];
                snprintf(result, sizeof(result), "{\"subscribed\":%s}",
                         subscribed ? "true" : "false");
                wv_complete_request(bridge, id);
                wv_queue_response_ok(bridge, id, result);
                return WV_RECEIVE_REQUEST;
            }
            if (strcmp(method, "files.drop") == 0) {
                int result = wv_bridge_process_drop_request(bridge, id,
                                                            payload, error,
                                                            error_len);
                return result == 0 ? WV_RECEIVE_REQUEST : WV_RECEIVE_REJECTED;
            }
            if (strcmp(method, "permission.request") == 0) {
                wv_json payload_json;
                int payload_root = wv_json_parse(&payload_json, payload,
                                                 payload_len);
                const char *permission = NULL;
                if (payload_root < 0 ||
                    wv_json_get_string(&payload_json, payload_root,
                                       "permission", &permission) != 0 ||
                    !permission ||
                    !(strcmp(permission, "camera") == 0 ||
                      strcmp(permission, "microphone") == 0 ||
                      strcmp(permission, "notifications") == 0 ||
                      strcmp(permission, "geolocation") == 0 ||
                      strcmp(permission, "clipboard-read") == 0 ||
                      strcmp(permission, "clipboard-write") == 0)) {
                    wv_complete_request(bridge, id);
                    wv_queue_response_error(bridge, id, "UNSUPPORTED_PERMISSION",
                                            "permission is not supported");
                    return WV_RECEIVE_REJECTED;
                }
                int allow = wv_bridge_check_permission(bridge, permission);
                char event_payload[256];
                snprintf(event_payload, sizeof(event_payload),
                         "{\"permission\":\"%s\",\"decision\":\"%s\"}",
                         permission, allow ? "allow" : "deny");
                char result[256];
                snprintf(result, sizeof(result),
                         "{\"permission\":\"%s\",\"decision\":\"%s\"}",
                         permission, allow ? "allow" : "deny");
                wv_complete_request(bridge, id);
                wv_bridge_emit_native_event(bridge, "permission.decided",
                                            event_payload);
                wv_bridge_emit(bridge, "permission.decided", event_payload);
                wv_queue_response_ok(bridge, id, result);
                return WV_RECEIVE_REQUEST;
            }
            wv_complete_request(bridge, id);
            wv_queue_response_error(bridge, id, "UNSUPPORTED_METHOD",
                                    "shared handler does not implement method");
            return WV_RECEIVE_REJECTED;
        }

        char envelope[NAXUI_SCHEMA_MAX_MESSAGE_BYTES];
        char rejection_code[64] = "";
        char rejection_message[WV_BRIDGE_MAX_REASON] = "";
        if (handler == WV_SCHEMA_HANDLER_NATIVE &&
            wv_validate_native_request(bridge, method, payload,
                                       rejection_code,
                                       sizeof(rejection_code),
                                       rejection_message,
                                       sizeof(rejection_message))) {
            wv_complete_request(bridge, id);
            wv_queue_response_error(bridge, id, rejection_code,
                                    rejection_message);
            wv_set_error(error, error_len, rejection_message);
            return WV_RECEIVE_REJECTED;
        }
        wv_writer writer = {envelope, sizeof(envelope), 0, 0};
        wv_write_cstr(&writer, "{\"naxui\":1,\"kind\":\"request\",\"id\":");
        wv_write_json_string(&writer, id);
        wv_write_cstr(&writer, ",\"method\":");
        wv_write_json_string(&writer, method);
        wv_write_cstr(&writer, ",\"payload\":");
        wv_write_cstr(&writer, payload);
        wv_write_cstr(&writer, "}");
        if (writer.failed) {
            wv_queue_response_error(bridge, id, "PAYLOAD_TOO_LARGE",
                                    "request envelope is too large");
            return WV_RECEIVE_REJECTED;
        }
        if (handler == WV_SCHEMA_HANDLER_NATIVE) {
            if (wv_queue_push(&bridge->native_requests, envelope,
                              writer.len) != 0) {
                wv_complete_request(bridge, id);
                wv_queue_response_error(bridge, id, "QUEUE_FULL",
                                        "native request queue is full");
                return WV_RECEIVE_REJECTED;
            }
        } else {
            if (wv_queue_push(&bridge->host_requests, envelope,
                              writer.len) != 0) {
                wv_complete_request(bridge, id);
                wv_queue_response_error(bridge, id, "QUEUE_FULL",
                                        "host request queue is full");
                return WV_RECEIVE_REJECTED;
            }
        }
        return WV_RECEIVE_REQUEST;
    }

    if (strcmp(kind, "event") == 0) {
        const char *event = NULL;
        if (wv_json_get_string(&parsed, root, "event", &event) != 0 ||
            !wv_schema_event_known(event)) {
            wv_set_error(error, error_len, "event is not in the schema");
            wv_queue_error_event(bridge, "UNKNOWN_EVENT",
                                 "event is not present in the generated schema");
            return WV_RECEIVE_REJECTED;
        }
        if (!wv_name_in_64(event, bridge->native_subs,
                           bridge->native_sub_count)) {
            wv_set_error(error, error_len, "event has no native subscription");
            wv_queue_error_event(bridge, "NOT_SUBSCRIBED",
                                 "native host has not subscribed to this event");
            return WV_RECEIVE_REJECTED;
        }
        int payload_node = wv_json_get(&parsed, root, "payload");
        const char *payload_start = "{}";
        size_t payload_len = 2;
        if (payload_node >= 0) {
            if (parsed.nodes[payload_node].type != WV_JSON_OBJECT) {
                wv_set_error(error, error_len,
                             "event payload must be a JSON object");
                wv_queue_error_event(bridge, "INVALID_PAYLOAD",
                                     "event payload must be a JSON object");
                return WV_RECEIVE_REJECTED;
            }
            payload_start = parsed.nodes[payload_node].raw_start;
            payload_len = (size_t) (parsed.nodes[payload_node].raw_end -
                                    parsed.nodes[payload_node].raw_start);
        }
        char message[NAXUI_SCHEMA_MAX_MESSAGE_BYTES];
        wv_writer writer = {message, sizeof(message), 0, 0};
        wv_write_cstr(&writer, "{\"naxui\":1,\"kind\":\"event\",\"event\":");
        wv_write_json_string(&writer, event);
        wv_write_cstr(&writer, ",\"payload\":");
        wv_write_raw(&writer, payload_start, payload_len);
        wv_write_cstr(&writer, "}");
        if (writer.failed ||
            wv_queue_push(&bridge->native_events, message, writer.len) != 0) {
            wv_set_error(error, error_len, "event queue is full");
            wv_queue_error_event(bridge, "QUEUE_FULL",
                                 "native event queue is full");
            return WV_RECEIVE_REJECTED;
        }
        return WV_RECEIVE_EVENT;
    }

    wv_set_error(error, error_len, "unknown typed envelope kind");
    wv_queue_error_event(bridge, "INVALID_KIND", "kind must be request or event");
    return WV_RECEIVE_REJECTED;
}

const char *wv_bridge_take_native_request(wv_bridge *bridge) {
    return bridge ? wv_queue_peek(&bridge->native_requests) : NULL;
}

const char *wv_bridge_take_host_request(wv_bridge *bridge) {
    return bridge ? wv_queue_peek(&bridge->host_requests) : NULL;
}

const char *wv_bridge_take_native_event(wv_bridge *bridge) {
    return bridge ? wv_queue_peek(&bridge->native_events) : NULL;
}

void wv_bridge_pop_native_request(wv_bridge *bridge) {
    if (bridge) wv_queue_pop(&bridge->native_requests);
}

void wv_bridge_pop_host_request(wv_bridge *bridge) {
    if (bridge) wv_queue_pop(&bridge->host_requests);
}

void wv_bridge_pop_native_event(wv_bridge *bridge) {
    if (bridge) wv_queue_pop(&bridge->native_events);
}

const char *wv_bridge_peek_outbound(wv_bridge *bridge) {
    return bridge ? wv_queue_peek(&bridge->outbound) : NULL;
}

void wv_bridge_pop_outbound(wv_bridge *bridge) {
    if (bridge) wv_queue_pop(&bridge->outbound);
}

int wv_bridge_respond_ok(wv_bridge *bridge, const char *id,
                         const char *result_json, char *error,
                         size_t error_len) {
    if (error && error_len) error[0] = 0;
    if (!bridge || !wv_valid_id(id)) {
        wv_set_error(error, error_len, "response id is invalid");
        return -1;
    }
    if (!result_json || !wv_valid_json_value(result_json)) {
        wv_set_error(error, error_len, "response result is not valid JSON");
        return -1;
    }
    int completed = wv_complete_request(bridge, id);
    if (completed != 0) {
        wv_set_error(error, error_len,
                     completed == -3 ? "duplicate response"
                                     : "request id is not pending");
        wv_queue_error_event(bridge, completed == -3
            ? "DUPLICATE_RESPONSE" : "UNKNOWN_REQUEST",
            completed == -3 ? "response was already sent"
                            : "request id is not pending");
        return completed;
    }
    int pushed = wv_queue_response_ok(bridge, id, result_json);
    if (pushed != 0) {
        wv_set_error(error, error_len, "response queue is full");
        return -1;
    }
    return 0;
}

int wv_bridge_respond_error(wv_bridge *bridge, const char *id,
                            const char *code, const char *message) {
    if (!bridge || !wv_valid_id(id)) return -1;
    int completed = wv_complete_request(bridge, id);
    if (completed != 0) {
        wv_queue_error_event(bridge, completed == -3
            ? "DUPLICATE_RESPONSE" : "UNKNOWN_REQUEST",
            completed == -3 ? "response was already sent"
                            : "request id is not pending");
        return completed;
    }
    return wv_queue_response_error(bridge, id, code, message);
}

int wv_bridge_emit(wv_bridge *bridge, const char *event,
                   const char *payload_json) {
    if (!bridge || !wv_schema_event_known(event) ||
        !wv_valid_json_value(payload_json)) {
        wv_bridge_error(bridge, "native event is invalid");
        return 0;
    }
    return wv_request_page_event(bridge, event, payload_json);
}

int wv_bridge_emit_native_event(wv_bridge *bridge, const char *event,
                                const char *payload_json) {
    if (!bridge || !wv_schema_event_known(event) ||
        !wv_valid_json_value(payload_json)) {
        return 0;
    }
    return wv_request_native_event(bridge, event, payload_json);
}

int wv_schema_method_known(const char *method) {
    return wv_name_in_list(method, NAXUI_SCHEMA_METHODS,
                           NAXUI_SCHEMA_METHOD_COUNT);
}

int wv_bridge_parse_request(const char *raw, char *id, size_t id_len,
                            char *method, size_t method_len,
                            char *payload, size_t payload_len,
                            char *reason, size_t reason_len) {
    if (reason && reason_len) reason[0] = 0;
    if (id && id_len) id[0] = 0;
    if (method && method_len) method[0] = 0;
    if (payload && payload_len) payload[0] = 0;
    if (!raw) return 0;
    wv_json parsed;
    int root = wv_json_parse(&parsed, raw, strlen(raw));
    if (root < 0 || parsed.nodes[root].type != WV_JSON_OBJECT) {
        wv_set_error(reason, reason_len, "request envelope is malformed");
        return 0;
    }
    const char *id_value = NULL;
    const char *method_value = NULL;
    if (wv_json_get_string(&parsed, root, "id", &id_value) != 0 ||
        wv_json_get_string(&parsed, root, "method", &method_value) != 0) {
        wv_set_error(reason, reason_len, "request id or method is missing");
        return 0;
    }
    int payload_node = wv_json_get(&parsed, root, "payload");
    wv_copy(id, id_len, id_value);
    wv_copy(method, method_len, method_value);
    if (payload_node >= 0) {
        size_t length = (size_t) (parsed.nodes[payload_node].raw_end -
                                  parsed.nodes[payload_node].raw_start);
        if (length + 1 > payload_len) {
            wv_set_error(reason, reason_len, "request payload buffer is too small");
            return 0;
        }
        memcpy(payload, parsed.nodes[payload_node].raw_start, length);
        payload[length] = 0;
    } else {
        wv_copy(payload, payload_len, "{}");
    }
    return 1;
}

int wv_bridge_get_string_field(const char *json, const char *key,
                               char *out, size_t out_len) {
    if (out && out_len) out[0] = 0;
    if (!json || !key) return 0;
    wv_json parsed;
    int root = wv_json_parse(&parsed, json, strlen(json));
    if (root < 0 || parsed.nodes[root].type != WV_JSON_OBJECT) return 0;
    const char *value = NULL;
    if (wv_json_get_string(&parsed, root, key, &value) != 0 ||
        !value || strlen(value) + 1 > out_len) {
        return 0;
    }
    wv_copy(out, out_len, value);
    return 1;
}

int wv_schema_event_known(const char *event) {
    return wv_name_in_list(event, NAXUI_SCHEMA_EVENTS,
                           NAXUI_SCHEMA_EVENT_COUNT);
}

int wv_schema_method_handler(const char *method) {
    if (wv_name_in_list(method, NAXUI_SCHEMA_SHARED_METHODS,
                        NAXUI_SCHEMA_SHARED_METHOD_COUNT)) {
        return WV_SCHEMA_HANDLER_SHARED;
    }
    if (wv_name_in_list(method, NAXUI_SCHEMA_NATIVE_METHODS,
                        NAXUI_SCHEMA_NATIVE_METHOD_COUNT)) {
        return WV_SCHEMA_HANDLER_NATIVE;
    }
    if (wv_name_in_list(method, NAXUI_SCHEMA_HOST_METHODS,
                        NAXUI_SCHEMA_HOST_METHOD_COUNT)) {
        return WV_SCHEMA_HANDLER_HOST;
    }
    return WV_SCHEMA_HANDLER_UNKNOWN;
}

wv_bridge *wv_bridge_new(void) {
    wv_bridge *bridge = (wv_bridge *) calloc(1, sizeof(wv_bridge));
    if (!bridge) return NULL;
    bridge->max_message = NAXUI_SCHEMA_MAX_MESSAGE_BYTES;
    bridge->external_open = 0;
    snprintf(bridge->platform, sizeof(bridge->platform), "unknown");
    return bridge;
}

void wv_bridge_free(wv_bridge *bridge) {
    if (!bridge) return;
    wv_queue_clear(&bridge->native_requests);
    wv_queue_clear(&bridge->host_requests);
    wv_queue_clear(&bridge->native_events);
    wv_queue_clear(&bridge->outbound);
    free(bridge);
}

const char *wv_bridge_last_error(const wv_bridge *bridge) {
    return bridge ? bridge->last_error : "";
}

unsigned long wv_bridge_dropped_count(const wv_bridge *bridge) {
    if (!bridge) return 0;
    return bridge->native_requests.dropped + bridge->host_requests.dropped +
           bridge->native_events.dropped + bridge->outbound.dropped;
}
