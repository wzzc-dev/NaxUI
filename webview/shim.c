// In-repo WebView backend for Linux (GTK3 + WebKitGTK 4.1).
// GTK and WebKit are loaded with dlopen so the package builds without
// development headers; only the runtime libraries are required.

#include <dlfcn.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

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

static const char *INJECT_JS =
    "window.naxui = window.naxui || {};"
    "window.naxui.post = function(s){"
    "  window.webkit.messageHandlers.naxui.postMessage(String(s));"
    "};"
    "window.naxui.receive = window.naxui.receive || function(s){"
    "  window.dispatchEvent(new CustomEvent('naxui-message',{detail:String(s)}));"
    "};";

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
    int next = w->msg_tail;
    snprintf(w->messages[next], sizeof(w->messages[next]), "%s", text);
    if (g_free) g_free((void *) text);
    w->msg_tail = (next + 1) % 32;
    if (w->msg_tail == w->msg_head) {
        w->msg_head = (w->msg_head + 1) % 32;
    }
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
webview_t *webview_create(int debug, void *parent) {
    (void) debug;
    (void) parent;
    if (!load_libs()) return NULL;
    if (!gtk_init_check(NULL, NULL)) return NULL;
    webview_t *w = (webview_t *) calloc(1, sizeof(webview_t));
    if (!w) return NULL;
    w->window = gtk_window_new(0);
    if (!w->window) {
        free(w);
        return NULL;
    }
    gtk_window_set_title(w->window, "NaxUI");
    gtk_window_set_default_size(w->window, 800, 600);
    w->webview = webkit_web_view_new();
    if (!w->webview) {
        gtk_widget_destroy(w->window);
        free(w);
        return NULL;
    }
    w->manager = webkit_web_view_get_user_content_manager(w->webview);
    if (w->manager && webkit_user_content_manager_register_script_message_handler(
                          w->manager, "naxui")) {
        g_signal_connect_data(w->manager, "script-message-received::naxui",
                              (void *) on_script_message, w, NULL, 0);
        void *script = webkit_user_script_new(INJECT_JS, 0, 0, NULL, NULL);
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

void webview_destroy(webview_t *w) {
    if (!w) return;
    if (w->window) gtk_widget_destroy(w->window);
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
    webkit_web_view_load_uri(w->webview, url);
}

void webview_eval(webview_t *w, const char *js) {
    if (!w || !w->webview || !js) return;
    webkit_web_view_evaluate_javascript(w->webview, js, -1, NULL, NULL, NULL, NULL, NULL);
}

// Pump pending GTK/WebKit events without entering a blocking main loop.
void webview_pump(webview_t *w) {
    (void) w;
    if (!g_gtk || !gtk_events_pending || !gtk_main_iteration_do) return;
    int guard = 0;
    while (gtk_events_pending() && guard < 64) {
        gtk_main_iteration_do(0);
        guard += 1;
    }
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
    char *out = (char *) malloc((size_t) n * 2 + 32);
    if (!out) return NULL;
    int at = 0;
    for (int i = 0; i < n; ++i) {
        unsigned char c = (unsigned char) text[i];
        if (c == '\\' || c == '"') {
            out[at++] = '\\';
            out[at++] = (char) c;
        } else if (c == '\n') {
            out[at++] = '\\'; out[at++] = 'n';
        } else if (c == '\r') {
            out[at++] = '\\'; out[at++] = 'r';
        } else if (c == '\t') {
            out[at++] = '\\'; out[at++] = 't';
        } else {
            out[at++] = (char) c;
        }
    }
    out[at] = 0;
    return out;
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
