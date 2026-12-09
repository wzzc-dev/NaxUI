// In-repo WebView backend for Linux (GTK3 + WebKitGTK 4.1).
// GTK and WebKit are loaded with dlopen so the package builds without
// development headers; only the runtime libraries are required.

#include <dlfcn.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "bridge.h"
#include "generated/bridge_generated.h"

typedef int gboolean;
typedef int gint;
typedef char gchar;
typedef unsigned long gulong;
typedef void *gpointer;

typedef struct {
    void *window;
    void *webview;
    void *manager;
    int msg_head;
    int msg_tail;
    char messages[32][4096];
    wv_bridge *bridge;
} webview_t;

// Nax links with a bare ld invocation; provide the symbol normally supplied
// by crtbegin.
void *__dso_handle = 0;

static void *g_gtk;
static void *g_gdk;
static void *g_webkit;
static void *g_gobject;
static void *g_glib;
static void *g_jsc;

static gboolean (*gtk_init_check)(int *, char ***);
static void *(*gtk_window_new)(int);
static void (*gtk_window_set_title)(void *, const char *);
static void (*gtk_window_set_default_size)(void *, gint, gint);
static void (*gtk_container_add)(void *, void *);
static void (*gtk_widget_show_all)(void *);
static void (*gtk_widget_destroy)(void *);
static void (*gtk_main)(void);
static void (*gtk_main_quit)(void);
static void (*gtk_window_present)(void *);
static int (*gtk_events_pending)(void);
static int (*gtk_main_iteration_do)(int);
static void *(*gdk_display_get_default)(void);
static const char *(*gdk_display_get_name)(void *);

static void *(*webkit_web_view_new)(void);
static void (*webkit_web_view_load_html)(void *, const char *, const char *);
static void (*webkit_web_view_load_uri)(void *, const char *);
static void (*webkit_web_view_evaluate_javascript)(void *, const char *, long,
                                                  const char *, const char *,
                                                  void *, void *, void *);
static void *(*webkit_web_view_get_user_content_manager)(void *);
static int (*webkit_user_content_manager_register_script_message_handler)(void *, const char *);
static void (*webkit_user_content_manager_add_script)(void *, void *);
static void *(*webkit_user_script_new)(const char *, int, int, const char *, const char *);
static void (*webkit_user_script_unref)(void *);
static void *(*webkit_javascript_result_get_js_value)(void *);
static unsigned long (*g_signal_connect_data)(void *, const char *, void *, void *,
                                              void *, int);
static void (*g_free)(void *);
static const char *(*jsc_value_to_string)(void *);

static char *js_quote(const char *text);
static void eval_js(webview_t *w, const char *js);
static void flush_typed_outbound(webview_t *w);
static void process_native_requests(webview_t *w);
static void emit_navigation_event(webview_t *w, const char *event,
                                  const char *url, const char *reason);

static const char *INJECT_JS_BASE =
    "window.naxui = window.naxui || {};"
    "window.naxui.post = function(s){"
    "  window.webkit.messageHandlers.naxui.postMessage(String(s));"
    "};"
    "window.naxui.receive = window.naxui.receive || function(s){"
    "  window.dispatchEvent(new CustomEvent('naxui-message',{detail:String(s)}));"
    "};";

static const char *inject_js(void) {
    static char *script;
    static int initialized;
    if (initialized) return script;
    initialized = 1;
    size_t need = strlen(INJECT_JS_BASE) + strlen(NAXUI_GENERATED_CLIENT_JS) +
                  512;
    script = (char *) malloc(need);
    if (!script) return INJECT_JS_BASE;
    snprintf(script, need,
             "%s\n%s\n"
             "window.naxui._typed=window.NaxUIWebView.installClient("
             "{transport:window.naxui.post});"
             "window.naxui.request=function(m,p,o){"
             "return window.naxui._typed.request(m,p,o);};"
             "window.naxui.on=function(e,h){"
             "return window.naxui._typed.on(e,h);};"
             "window.naxui.emit=function(e,p){"
             "return window.naxui._typed.emit(e,p);};"
             "window.naxui.ready=true;",
             INJECT_JS_BASE, NAXUI_GENERATED_CLIENT_JS);
    return script;
}

static void on_script_message(void *manager, void *value, void *user_data) {
    (void) manager;
    webview_t *w = (webview_t *) user_data;
    if (!w || !value || !jsc_value_to_string) return;
    void *js_value = value;
    if (webkit_javascript_result_get_js_value) {
        js_value = webkit_javascript_result_get_js_value(value);
    }
    const char *text = jsc_value_to_string(js_value);
    if (!text) return;
    if (w->bridge) {
        char error[WV_BRIDGE_MAX_REASON] = "";
        wv_receive_result result =
            wv_bridge_receive(w->bridge, text, strlen(text), error,
                              sizeof(error));
        if (result == WV_RECEIVE_LEGACY) {
            int next = w->msg_tail;
            snprintf(w->messages[next], sizeof(w->messages[next]), "%s", text);
            w->msg_tail = (next + 1) % 32;
            if (w->msg_tail == w->msg_head) {
                w->msg_head = (w->msg_head + 1) % 32;
            }
        } else {
            process_native_requests(w);
            flush_typed_outbound(w);
        }
    } else {
        int next = w->msg_tail;
        snprintf(w->messages[next], sizeof(w->messages[next]), "%s", text);
        w->msg_tail = (next + 1) % 32;
        if (w->msg_tail == w->msg_head) {
            w->msg_head = (w->msg_head + 1) % 32;
        }
    }
    if (g_free) g_free((void *) text);
}

static int load_libs(void) {
    if (g_gtk && g_webkit && g_gobject && g_glib && g_jsc) return 1;
    g_gtk = dlopen("libgtk-3.so.0", RTLD_NOW | RTLD_GLOBAL);
    if (!g_gtk) return 0;
    g_gdk = dlopen("libgdk-3.so.0", RTLD_NOW | RTLD_GLOBAL);
    g_webkit = dlopen("libwebkit2gtk-4.1.so.0", RTLD_NOW | RTLD_GLOBAL);
    if (!g_webkit) return 0;
    g_gobject = dlopen("libgobject-2.0.so.0", RTLD_NOW | RTLD_GLOBAL);
    if (!g_gobject) return 0;
    g_glib = dlopen("libglib-2.0.so.0", RTLD_NOW | RTLD_GLOBAL);
    if (!g_glib) return 0;
    g_jsc = dlopen("libjavascriptcoregtk-4.1.so.0", RTLD_NOW | RTLD_GLOBAL);
    if (!g_jsc) return 0;
#define SYM(lib, name, type) \
    do { *(void **) (&name) = dlsym(lib, #name); if (!name) return 0; } while (0)
    SYM(g_gtk, gtk_init_check, void *);
    SYM(g_gtk, gtk_window_new, void *);
    SYM(g_gtk, gtk_window_set_title, void *);
    SYM(g_gtk, gtk_window_set_default_size, void *);
    SYM(g_gtk, gtk_container_add, void *);
    SYM(g_gtk, gtk_widget_show_all, void *);
    SYM(g_gtk, gtk_widget_destroy, void *);
    SYM(g_gtk, gtk_main, void *);
    SYM(g_gtk, gtk_main_quit, void *);
    SYM(g_gtk, gtk_window_present, void *);
    SYM(g_gtk, gtk_events_pending, void *);
    SYM(g_gtk, gtk_main_iteration_do, void *);
    if (g_gdk) {
        gdk_display_get_default = (void *(*)(void)) dlsym(g_gdk, "gdk_display_get_default");
        gdk_display_get_name =
            (const char *(*)(void *)) dlsym(g_gdk, "gdk_display_get_name");
    }
    SYM(g_webkit, webkit_web_view_new, void *);
    SYM(g_webkit, webkit_web_view_load_html, void *);
    SYM(g_webkit, webkit_web_view_load_uri, void *);
    SYM(g_webkit, webkit_web_view_evaluate_javascript, void *);
    SYM(g_webkit, webkit_web_view_get_user_content_manager, void *);
    SYM(g_webkit, webkit_user_content_manager_register_script_message_handler, void *);
    SYM(g_webkit, webkit_user_content_manager_add_script, void *);
    SYM(g_webkit, webkit_user_script_new, void *);
    SYM(g_webkit, webkit_user_script_unref, void *);
    SYM(g_webkit, webkit_javascript_result_get_js_value, void *);
    SYM(g_gobject, g_signal_connect_data, void *);
    SYM(g_glib, g_free, void *);
    SYM(g_jsc, jsc_value_to_string, void *);
#undef SYM
    return 1;
}

int webview_available(void) {
    return load_libs();
}

const char *webview_diagnostic(void) {
    if (g_gtk && g_webkit && g_gobject && g_glib && g_jsc) {
        return "WebKitGTK 4.1 runtime available";
    }
    if (!load_libs()) {
        return "WebKitGTK 4.1 runtime unavailable: need libgtk-3.so.0, "
               "libwebkit2gtk-4.1.so.0, libgobject-2.0.so.0, libglib-2.0.so.0, "
               "and libjavascriptcoregtk-4.1.so.0";
    }
    return "WebKitGTK 4.1 runtime available";
}

int webview_ready(webview_t *w) {
    (void) w;
    return 1;
}

const char *webview_last_eval(webview_t *w) {
    (void) w;
    return "";
}

int webview_window_visible(webview_t *w) {
    (void) w;
    return 1;
}

// debug is accepted for API compatibility; the inspector needs extra GTK
// settings and is left for a later iteration.
static webview_t *create_webview(int debug, void *parent,
                                 const char *policy) {
    (void) debug;
    (void) parent;
    if (!load_libs()) return NULL;
    if (!gtk_init_check(NULL, NULL)) return NULL;
    webview_t *w = (webview_t *) calloc(1, sizeof(webview_t));
    if (!w) return NULL;
    w->bridge = wv_bridge_new();
    if (!w->bridge) {
        free(w);
        return NULL;
    }
    wv_bridge_set_platform(w->bridge, "linux");
    if (policy) {
        char error[WV_BRIDGE_MAX_REASON] = "";
        if (!wv_bridge_configure(w->bridge, policy, error, sizeof(error))) {
            wv_bridge_free(w->bridge);
            free(w);
            return NULL;
        }
    }
    w->window = gtk_window_new(0);
    if (!w->window) {
        wv_bridge_free(w->bridge);
        free(w);
        return NULL;
    }
    gtk_window_set_title(w->window, "NaxUI");
    gtk_window_set_default_size(w->window, 800, 600);
    w->webview = webkit_web_view_new();
    if (!w->webview) {
        gtk_widget_destroy(w->window);
        wv_bridge_free(w->bridge);
        free(w);
        return NULL;
    }
    w->manager = webkit_web_view_get_user_content_manager(w->webview);
    if (w->manager && webkit_user_content_manager_register_script_message_handler(
                          w->manager, "naxui")) {
        g_signal_connect_data(w->manager, "script-message-received::naxui",
                              (void *) on_script_message, w, NULL, 0);
        void *script = webkit_user_script_new(inject_js(), 0, 0, NULL, NULL);
        if (script) {
            webkit_user_content_manager_add_script(w->manager, script);
            if (webkit_user_script_unref) webkit_user_script_unref(script);
        }
    }
    gtk_container_add(w->window, w->webview);
    gtk_widget_show_all(w->window);
    gtk_window_present(w->window);
    const char *display_name = NULL;
    if (gdk_display_get_default && gdk_display_get_name) {
        void *display = gdk_display_get_default();
        if (display) display_name = gdk_display_get_name(display);
    }
    fprintf(stderr, "webview: GTK3 + WebKitGTK 4.1 (%s)\n",
            display_name ? display_name : "unknown display");
    return w;
}

webview_t *webview_create(int debug, void *parent) {
    return create_webview(debug, parent, NULL);
}

webview_t *webview_create_with_policy(int debug, void *parent,
                                      const char *policy) {
    if (!policy) return NULL;
    return create_webview(debug, parent, policy);
}

void webview_destroy(webview_t *w) {
    if (!w) return;
    if (w->window) gtk_widget_destroy(w->window);
    if (w->bridge) wv_bridge_free(w->bridge);
    free(w);
}

void webview_run(webview_t *w) {
    (void) w;
    if (g_gtk && gtk_main) gtk_main();
}

void webview_terminate(webview_t *w) {
    (void) w;
    if (g_gtk && gtk_main_quit) gtk_main_quit();
}

void webview_set_title(webview_t *w, const char *title) {
    if (!w || !w->window || !title) return;
    gtk_window_set_title(w->window, title);
}

void webview_set_size(webview_t *w, int width, int height, int hint) {
    (void) hint;
    if (!w || !w->window) return;
    gtk_window_set_default_size(w->window, width, height);
}

void webview_set_html(webview_t *w, const char *html) {
    if (!w || !w->webview || !html) return;
    webkit_web_view_load_html(w->webview, html, NULL);
}

void webview_navigate(webview_t *w, const char *url) {
    if (!w || !w->webview || !url) return;
    char reason[WV_BRIDGE_MAX_REASON] = "";
    if (!w->bridge || !wv_bridge_configured(w->bridge)) {
        snprintf(reason, sizeof(reason), "navigation policy is not configured");
        wv_bridge_set_last_error(w->bridge, reason);
        emit_navigation_event(w, "navigation.denied", url, reason);
        flush_typed_outbound(w);
        return;
    }
    if (!wv_bridge_check_url(w->bridge, url, WV_URL_NAVIGATION,
                             reason, sizeof(reason))) {
        wv_bridge_set_last_error(w->bridge, reason);
        emit_navigation_event(w, "navigation.denied", url, reason);
        flush_typed_outbound(w);
        return;
    }
    webkit_web_view_load_uri(w->webview, url);
    emit_navigation_event(w, "navigation.allowed", url, NULL);
    flush_typed_outbound(w);
}

void webview_eval(webview_t *w, const char *js) {
    if (!w || !w->webview || !js) return;
    webkit_web_view_evaluate_javascript(w->webview, js, -1, NULL, NULL, NULL, NULL, NULL);
}

// Pump pending GTK/WebKit events without entering a blocking main loop.
void webview_pump(webview_t *w) {
    if (!g_gtk || !gtk_events_pending || !gtk_main_iteration_do) return;
    int guard = 0;
    while (gtk_events_pending() && guard < 64) {
        gtk_main_iteration_do(0);
        guard += 1;
    }
    process_native_requests(w);
    flush_typed_outbound(w);
}

// Return the oldest message posted by the page, or NULL when the queue is
// empty. The pointer stays valid until the next poll call.
const char *webview_poll_message(webview_t *w) {
    if (!w || w->msg_head == w->msg_tail) return NULL;
    char *out = w->messages[w->msg_head];
    w->msg_head = (w->msg_head + 1) % 32;
    return out;
}

static char *js_quote(const char *text) {
    int n = (int) strlen(text);
    char *out = (char *) malloc((size_t) n * 6 + 32);
    if (!out) return NULL;
    int at = 0;
    for (int i = 0; i < n; ++i) {
        unsigned char c = (unsigned char) text[i];
        if (c == '\\' || c == '"') {
            out[at++] = '\\';
            out[at++] = (char) c;
        } else if (c < 0x20) {
            static const char hex[] = "0123456789abcdef";
            out[at++] = '\\';
            out[at++] = 'u';
            out[at++] = '0';
            out[at++] = '0';
            out[at++] = hex[c >> 4];
            out[at++] = hex[c & 0xf];
        } else {
            out[at++] = (char) c;
        }
    }
    out[at] = 0;
    return out;
}

static void eval_js(webview_t *w, const char *js) {
    if (!w || !w->webview || !js) return;
    webkit_web_view_evaluate_javascript(w->webview, js, -1, NULL, NULL,
                                        NULL, NULL, NULL);
}

static void flush_typed_outbound(webview_t *w) {
    if (!w || !w->bridge) return;
    const char *message = wv_bridge_peek_outbound(w->bridge);
    while (message) {
        char *quoted = js_quote(message);
        if (!quoted) return;
        size_t need = strlen(quoted) + 160;
        char *js = (char *) malloc(need);
        if (!js) {
            free(quoted);
            return;
        }
        snprintf(js, need,
                 "if(window.naxui&&window.naxui._typed&&"
                 "typeof window.naxui._typed.receive==='function'){"
                 "window.naxui._typed.receive(\"%s\");"
                 "}else if(window.naxui&&window.naxui.receive){"
                 "window.naxui.receive(\"%s\");}",
                 quoted, quoted);
        eval_js(w, js);
        free(quoted);
        free(js);
        wv_bridge_pop_outbound(w->bridge);
        message = wv_bridge_peek_outbound(w->bridge);
    }
}

static void process_native_requests(webview_t *w) {
    if (!w || !w->bridge) return;
    while (1) {
        const char *raw = wv_bridge_take_native_request(w->bridge);
        if (!raw) break;
        char copy[NAXUI_SCHEMA_MAX_MESSAGE_BYTES];
        snprintf(copy, sizeof(copy), "%s", raw);
        wv_bridge_pop_native_request(w->bridge);
        char id[WV_BRIDGE_MAX_ID + 1] = "";
        char method[WV_BRIDGE_MAX_NAME + 1] = "";
        char payload[NAXUI_SCHEMA_MAX_MESSAGE_BYTES] = "{}";
        char reason[WV_BRIDGE_MAX_REASON] = "";
        if (!wv_bridge_parse_request(copy, id, sizeof(id), method,
                                     sizeof(method), payload, sizeof(payload),
                                     reason, sizeof(reason))) {
            wv_bridge_set_last_error(w->bridge, reason);
            continue;
        }
        if (strcmp(method, "navigation.navigate") == 0) {
            char url[WV_BRIDGE_MAX_PATH] = "";
            if (wv_bridge_get_string_field(payload, "url", url,
                                           sizeof(url)) &&
                wv_bridge_check_url(w->bridge, url, WV_URL_NAVIGATION,
                                    reason, sizeof(reason))) {
                webkit_web_view_load_uri(w->webview, url);
                char *quoted = js_quote(url);
                char result[WV_BRIDGE_MAX_PATH * 6 + 32];
                if (quoted) {
                    snprintf(result, sizeof(result),
                             "{\"url\":\"%s\"}", quoted);
                    free(quoted);
                    wv_bridge_respond_ok(w->bridge, id, result, NULL, 0);
                } else {
                    wv_bridge_respond_error(w->bridge, id, "OUT_OF_MEMORY",
                                            "could not encode navigation result");
                }
                emit_navigation_event(w, "navigation.allowed", url, NULL);
            } else {
                if (!reason[0]) {
                    snprintf(reason, sizeof(reason),
                             "navigation.navigate requires a string url");
                }
                wv_bridge_set_last_error(w->bridge, reason);
                emit_navigation_event(w, "navigation.denied", url, reason);
                wv_bridge_respond_error(w->bridge, id, "NAVIGATION_DENIED",
                                        reason);
            }
        } else {
            wv_bridge_respond_error(w->bridge, id, "UNSUPPORTED_PLATFORM",
                                    "Linux GTK3/WebKitGTK exposes this method only through the shared bridge");
        }
    }
}

static void emit_navigation_event(webview_t *w, const char *event,
                                  const char *url, const char *reason) {
    if (!w || !w->bridge || !event) return;
    char *quoted_url = js_quote(url ? url : "");
    char *quoted_reason = js_quote(reason ? reason : "");
    if (!quoted_url || !quoted_reason) {
        free(quoted_url);
        free(quoted_reason);
        return;
    }
    char payload[WV_BRIDGE_MAX_PATH * 12 + 128];
    if (reason) {
        snprintf(payload, sizeof(payload),
                 "{\"url\":\"%s\",\"reason\":\"%s\"}",
                 quoted_url, quoted_reason);
    } else {
        snprintf(payload, sizeof(payload), "{\"url\":\"%s\"}", quoted_url);
    }
    free(quoted_url);
    free(quoted_reason);
    wv_bridge_emit_native_event(w->bridge, event, payload);
    wv_bridge_emit(w->bridge, event, payload);
}

// Deliver a native message to the page through window.naxui.receive().
void webview_post(webview_t *w, const char *text) {
    if (!w || !w->webview || !text) return;
    char *quoted = js_quote(text);
    if (!quoted) return;
    size_t need = strlen(quoted) + 80;
    char *js = (char *) malloc(need);
    if (!js) {
        free(quoted);
        return;
    }
    snprintf(js, need,
             "window.naxui&&window.naxui.receive&&window.naxui.receive(\"%s\");",
             quoted);
    free(quoted);
    webkit_web_view_evaluate_javascript(w->webview, js, -1, NULL, NULL, NULL, NULL, NULL);
    free(js);
}

int webview_configure_policy(webview_t *w, const char *policy) {
    if (!w || !w->bridge || !policy) return 0;
    char error[WV_BRIDGE_MAX_REASON] = "";
    return wv_bridge_configure(w->bridge, policy, error, sizeof(error)) ? 1 : 0;
}

const char *webview_policy_error(webview_t *w) {
    if (!w || !w->bridge) return "no WebView handle";
    return wv_bridge_config_error(w->bridge);
}

const char *webview_poll_request(webview_t *w) {
    if (!w || !w->bridge) return "";
    const char *request = wv_bridge_take_host_request(w->bridge);
    if (!request) return "";
    static char copy[NAXUI_SCHEMA_MAX_MESSAGE_BYTES];
    snprintf(copy, sizeof(copy), "%s", request);
    wv_bridge_pop_host_request(w->bridge);
    return copy;
}

const char *webview_poll_event(webview_t *w) {
    if (!w || !w->bridge) return "";
    const char *event = wv_bridge_take_native_event(w->bridge);
    if (!event) return "";
    static char copy[NAXUI_SCHEMA_MAX_MESSAGE_BYTES];
    snprintf(copy, sizeof(copy), "%s", event);
    wv_bridge_pop_native_event(w->bridge);
    return copy;
}

int webview_respond_ok(webview_t *w, const char *id,
                       const char *result_json) {
    if (!w || !w->bridge) return -1;
    char error[WV_BRIDGE_MAX_REASON] = "";
    int rc = wv_bridge_respond_ok(w->bridge, id, result_json, error,
                                  sizeof(error));
    if (rc == 0) flush_typed_outbound(w);
    return rc;
}

int webview_respond_error(webview_t *w, const char *id,
                          const char *code, const char *message) {
    if (!w || !w->bridge) return -1;
    int rc = wv_bridge_respond_error(w->bridge, id, code, message);
    if (rc == 0) flush_typed_outbound(w);
    return rc;
}

int webview_subscribe(webview_t *w, const char *event) {
    if (!w || !w->bridge) return 0;
    return wv_bridge_subscribe_native(w->bridge, event) ? 1 : 0;
}

int webview_unsubscribe(webview_t *w, const char *event) {
    if (!w || !w->bridge) return 0;
    return wv_bridge_unsubscribe_native(w->bridge, event) ? 1 : 0;
}

int webview_emit(webview_t *w, const char *event, const char *payload_json) {
    if (!w || !w->bridge) return 0;
    int ok = wv_bridge_emit(w->bridge, event, payload_json) ? 1 : 0;
    flush_typed_outbound(w);
    return ok;
}

const char *webview_last_error(webview_t *w) {
    if (!w || !w->bridge) return "";
    return wv_bridge_last_error(w->bridge);
}

int webview_deliver_drop_paths(webview_t *w, const char *paths_json) {
    if (!w || !w->bridge) return 0;
    int ok = wv_bridge_deliver_drop_paths(w->bridge, paths_json) ? 1 : 0;
    flush_typed_outbound(w);
    return ok;
}
