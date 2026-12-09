// Windows WebView2 backend for NaxUI.
//
// WebView2 is a COM API.  The SDK ships WebView2Loader.dll, which is loaded at
// runtime so this package builds without an import library or development
// headers.  The public WebView2.h from the pinned NuGet package is compiled in
// C mode (CINTERFACE/COBJMACROS), keeping the ABI honest: the same interfaces
// the real runtime implements are the ones called here.
#define CINTERFACE
#define COBJMACROS
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <objbase.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <wchar.h>
#include <shlwapi.h>
#include <shellapi.h>
#include "WebView2.h"
#include "bridge.h"
#include "generated/bridge_generated.h"

#define WV_MSG_MAX 4096
#define WV_MSG_QUEUE 32
#define WV_DOWNLOAD_MAX 16

typedef struct webview_s webview_t;
typedef struct wv_handler_s wv_handler;
typedef struct wv_download_entry_s wv_download_entry;

typedef HRESULT (STDAPICALLTYPE *create_env_fn)(
    PCWSTR browser_executable_folder,
    PCWSTR user_data_folder,
    ICoreWebView2EnvironmentOptions *options,
    ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler *handler);
typedef HRESULT (STDAPICALLTYPE *browser_version_fn)(PCWSTR browser_executable_folder,
                                                     LPWSTR *version_info);

struct wv_handler_s {
    const void *lpVtbl;
    LONG ref;
    webview_t *owner;
    int kind;
    const IID *iid;
    void *extra;
};

struct wv_download_entry_s {
    char id[64];
    char uri[WV_BRIDGE_MAX_PATH];
    char path[WV_BRIDGE_MAX_PATH];
    long long total_bytes;
    long long received_bytes;
    ICoreWebView2DownloadOperation *operation;
    wv_handler *bytes_handler;
    wv_handler *state_handler;
    EventRegistrationToken bytes_token;
    EventRegistrationToken state_token;
    int bytes_token_set;
    int state_token_set;
    int active;
    int cancelled;
    unsigned long long sequence;
};

struct webview_s {
    HWND hwnd;
    ICoreWebView2Environment *environment;
    ICoreWebView2Controller *controller;
    ICoreWebView2 *webview;
    ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler *env_handler;
    ICoreWebView2CreateCoreWebView2ControllerCompletedHandler *controller_handler;
    ICoreWebView2WebMessageReceivedEventHandler *message_handler;
    EventRegistrationToken message_token;
    int message_token_set;
    int ready;
    int failed;
    wchar_t user_data[1024];
    char pending_html[262144];
    int has_pending_html;
    char pending_url[2048];
    int has_pending_url;
    char pending_eval[8192];
    int has_pending_eval;
    int msg_head;
    int msg_tail;
    char messages[WV_MSG_QUEUE][WV_MSG_MAX];
    char last_eval[WV_MSG_MAX];
    wv_bridge *bridge;
    int typed_flushing;
    int initial_document_ready;
    int initial_document_probe_inflight;
    int initial_about_blank_allowed;
    int internal_html_navigation;
    wv_handler *nav_handler;
    EventRegistrationToken nav_token;
    int nav_token_set;
    wv_handler *nav_completed_handler;
    EventRegistrationToken nav_completed_token;
    int nav_completed_token_set;
    wv_handler *new_window_handler;
    EventRegistrationToken new_window_token;
    int new_window_token_set;
    wv_handler *download_handler;
    EventRegistrationToken download_token;
    int download_token_set;
    wv_handler *permission_handler;
    EventRegistrationToken permission_token;
    int permission_token_set;
    wv_handler *resource_handler;
    EventRegistrationToken resource_token;
    int resource_token_set;
    wv_download_entry downloads[WV_DOWNLOAD_MAX];
    unsigned long long download_sequence;
    char print_request_id[WV_BRIDGE_MAX_ID + 1];
    char print_path[WV_BRIDGE_MAX_PATH];
    int print_pending;
};

// Nax links with a bare ld invocation; provide the symbol normally supplied by
// crtbegin.
void *__dso_handle = 0;

static HMODULE g_loader;
static create_env_fn g_create_env;
static browser_version_fn g_browser_version;
static int g_loader_checked;
static int g_runtime_ok;
static int g_com_initialized;
static char g_diagnostic[1024] = "WebView2 has not been probed yet.";
static const wchar_t *WINDOW_CLASS = L"NaxUIWebView2";

typedef void (WINAPI *co_task_mem_free_fn)(LPVOID);
typedef HRESULT (WINAPI *co_initialize_ex_fn)(LPVOID, DWORD);

static co_task_mem_free_fn g_co_task_mem_free;
static co_initialize_ex_fn g_co_initialize_ex;
static int g_ole_checked;
static int g_ole_ok;

static void set_diag(const char *text) {
    snprintf(g_diagnostic, sizeof(g_diagnostic), "%s", text ? text : "");
}

static void set_diag_hr(const char *prefix, HRESULT hr) {
    snprintf(g_diagnostic, sizeof(g_diagnostic), "%s (HRESULT=0x%08lx)",
             prefix, (unsigned long) hr);
}

static int load_ole32(void) {
    if (g_ole_checked) return g_ole_ok;
    g_ole_checked = 1;
    HMODULE ole32 = LoadLibraryW(L"ole32.dll");
    if (ole32) {
        g_co_task_mem_free = (co_task_mem_free_fn) (void *)
            GetProcAddress(ole32, "CoTaskMemFree");
        g_co_initialize_ex = (co_initialize_ex_fn) (void *)
            GetProcAddress(ole32, "CoInitializeEx");
    }
    g_ole_ok = g_co_task_mem_free && g_co_initialize_ex;
    if (!g_ole_ok) {
        set_diag("ole32.dll does not export CoTaskMemFree/CoInitializeEx; "
                 "the Windows COM runtime is required for WebView2.");
    }
    return g_ole_ok;
}

static void wv_co_task_mem_free(LPVOID block) {
    if (block && load_ole32()) g_co_task_mem_free(block);
}

static HRESULT wv_co_initialize_ex(LPVOID reserved, DWORD flags) {
    if (!load_ole32()) return E_FAIL;
    return g_co_initialize_ex(reserved, flags);
}

static void utf8_to_wide(const char *text, wchar_t *out, int out_chars) {
    if (!out || out_chars <= 0) return;
    out[0] = 0;
    if (!text) return;
    MultiByteToWideChar(CP_UTF8, 0, text, -1, out, out_chars);
    out[out_chars - 1] = 0;
}

static void wide_to_utf8(const wchar_t *text, char *out, int out_bytes) {
    if (!out || out_bytes <= 0) return;
    out[0] = 0;
    if (!text) return;
    WideCharToMultiByte(CP_UTF8, 0, text, -1, out, out_bytes, NULL, NULL);
    out[out_bytes - 1] = 0;
}

static int load_loader(void) {
    if (g_loader_checked) return g_loader && g_create_env && g_runtime_ok;
    g_loader_checked = 1;
    if (!load_ole32()) return 0;

    g_loader = LoadLibraryW(L"WebView2Loader.dll");
    if (!g_loader) {
        set_diag("WebView2Loader.dll was not found. Copy it next to the executable "
                 "from Microsoft.Web.WebView2 NuGet build/native/x64 (pinned by "
                 "scripts/build-webview.ps1), or add its directory to PATH.");
        return 0;
    }

    g_create_env = (create_env_fn) (void *) GetProcAddress(
        g_loader, "CreateCoreWebView2EnvironmentWithOptions");
    g_browser_version = (browser_version_fn) (void *) GetProcAddress(
        g_loader, "GetAvailableCoreWebView2BrowserVersionString");
    if (!g_create_env || !g_browser_version) {
        set_diag("WebView2Loader.dll does not export the expected WebView2 "
                 "environment entry points; replace it with the pinned SDK loader.");
        return 0;
    }

    LPWSTR version = NULL;
    HRESULT hr = g_browser_version(NULL, &version);
    if (FAILED(hr) || !version || !version[0]) {
        set_diag_hr("WebView2 Runtime is not installed or cannot be located by the "
                    "loader; install Microsoft Edge WebView2 Runtime (Evergreen)",
                    hr);
        if (version) wv_co_task_mem_free(version);
        return 0;
    }
    char version_utf8[256];
    wide_to_utf8(version, version_utf8, sizeof(version_utf8));
    snprintf(g_diagnostic, sizeof(g_diagnostic),
             "WebView2 runtime %s via WebView2Loader.dll", version_utf8);
    wv_co_task_mem_free(version);
    g_runtime_ok = 1;
    return 1;
}

int webview_available(void) {
    return load_loader() ? 1 : 0;
}

const char *webview_diagnostic(void) {
    load_loader();
    return g_diagnostic;
}

typedef struct env_handler_s {
    ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler iface;
    LONG ref;
    webview_t *owner;
} env_handler_t;

typedef struct controller_handler_s {
    ICoreWebView2CreateCoreWebView2ControllerCompletedHandler iface;
    LONG ref;
    webview_t *owner;
} controller_handler_t;

typedef struct message_handler_s {
    ICoreWebView2WebMessageReceivedEventHandler iface;
    LONG ref;
    webview_t *owner;
} message_handler_t;

typedef struct add_script_handler_s {
    ICoreWebView2AddScriptToExecuteOnDocumentCreatedCompletedHandler iface;
    LONG ref;
    webview_t *owner;
} add_script_handler_t;

typedef struct exec_handler_s {
    ICoreWebView2ExecuteScriptCompletedHandler iface;
    LONG ref;
    webview_t *owner;
    int typed;
    int initial_probe;
} exec_handler_t;

static ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandlerVtbl
    env_handler_vtbl;
static ICoreWebView2CreateCoreWebView2ControllerCompletedHandlerVtbl
    controller_handler_vtbl;

static HRESULT STDMETHODCALLTYPE env_handler_QueryInterface(
    ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler *This,
    REFIID riid, void **ppv) {
    if (!ppv) return E_POINTER;
    if (IsEqualIID(riid, &IID_IUnknown) ||
        IsEqualIID(riid, &IID_ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler)) {
        *ppv = This;
        return S_OK;
    }
    *ppv = NULL;
    return E_NOINTERFACE;
}

static ULONG STDMETHODCALLTYPE env_handler_AddRef(
    ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler *This) {
    env_handler_t *h = (env_handler_t *) This;
    return (ULONG) InterlockedIncrement(&h->ref);
}

static ULONG STDMETHODCALLTYPE env_handler_Release(
    ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler *This) {
    env_handler_t *h = (env_handler_t *) This;
    LONG ref = InterlockedDecrement(&h->ref);
    if (ref == 0) free(h);
    return (ULONG) ref;
}

static void apply_pending(webview_t *w);
static void flush_typed_outbound(webview_t *w);
static void process_native_requests(webview_t *w);
static void probe_initial_document(webview_t *w);

static HRESULT STDMETHODCALLTYPE env_handler_Invoke(
    ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler *This,
    HRESULT error_code, ICoreWebView2Environment *result) {
    env_handler_t *h = (env_handler_t *) This;
    webview_t *w = h->owner;
    if (FAILED(error_code) || !result) {
        w->failed = 1;
        set_diag_hr("CreateCoreWebView2EnvironmentWithOptions failed", error_code);
        return error_code;
    }
    w->environment = result;
    ICoreWebView2Environment_AddRef(result);

    controller_handler_t *ch = (controller_handler_t *) calloc(1, sizeof(*ch));
    if (!ch) {
        w->failed = 1;
        set_diag("out of memory allocating the WebView2 controller handler");
        return E_OUTOFMEMORY;
    }
    ch->ref = 1;
    ch->owner = w;
    w->controller_handler =
        (ICoreWebView2CreateCoreWebView2ControllerCompletedHandler *) ch;
    ch->iface.lpVtbl = &controller_handler_vtbl;

    HRESULT hr = ICoreWebView2Environment_CreateCoreWebView2Controller(
        result, w->hwnd,
        (ICoreWebView2CreateCoreWebView2ControllerCompletedHandler *) ch);
    if (FAILED(hr)) {
        w->failed = 1;
        set_diag_hr("CreateCoreWebView2Controller failed", hr);
    }
    return hr;
}

static ULONG STDMETHODCALLTYPE controller_handler_AddRef(
    ICoreWebView2CreateCoreWebView2ControllerCompletedHandler *This) {
    controller_handler_t *h = (controller_handler_t *) This;
    return (ULONG) InterlockedIncrement(&h->ref);
}

static ULONG STDMETHODCALLTYPE controller_handler_Release(
    ICoreWebView2CreateCoreWebView2ControllerCompletedHandler *This) {
    controller_handler_t *h = (controller_handler_t *) This;
    LONG ref = InterlockedDecrement(&h->ref);
    if (ref == 0) free(h);
    return (ULONG) ref;
}

static HRESULT STDMETHODCALLTYPE controller_handler_QueryInterface(
    ICoreWebView2CreateCoreWebView2ControllerCompletedHandler *This,
    REFIID riid, void **ppv) {
    if (!ppv) return E_POINTER;
    if (IsEqualIID(riid, &IID_IUnknown) ||
        IsEqualIID(riid, &IID_ICoreWebView2CreateCoreWebView2ControllerCompletedHandler)) {
        *ppv = This;
        return S_OK;
    }
    *ppv = NULL;
    return E_NOINTERFACE;
}

static HRESULT STDMETHODCALLTYPE controller_handler_Invoke(
    ICoreWebView2CreateCoreWebView2ControllerCompletedHandler *This,
    HRESULT error_code, ICoreWebView2Controller *result);

static ICoreWebView2CreateCoreWebView2ControllerCompletedHandlerVtbl
    controller_handler_vtbl = {
        controller_handler_QueryInterface,
        controller_handler_AddRef,
        controller_handler_Release,
        controller_handler_Invoke,
};

static ULONG STDMETHODCALLTYPE message_handler_AddRef(
    ICoreWebView2WebMessageReceivedEventHandler *This) {
    message_handler_t *h = (message_handler_t *) This;
    return (ULONG) InterlockedIncrement(&h->ref);
}

static ULONG STDMETHODCALLTYPE message_handler_Release(
    ICoreWebView2WebMessageReceivedEventHandler *This) {
    message_handler_t *h = (message_handler_t *) This;
    LONG ref = InterlockedDecrement(&h->ref);
    if (ref == 0) free(h);
    return (ULONG) ref;
}

static HRESULT STDMETHODCALLTYPE message_handler_QueryInterface(
    ICoreWebView2WebMessageReceivedEventHandler *This,
    REFIID riid, void **ppv) {
    if (!ppv) return E_POINTER;
    if (IsEqualIID(riid, &IID_IUnknown) ||
        IsEqualIID(riid, &IID_ICoreWebView2WebMessageReceivedEventHandler)) {
        *ppv = This;
        return S_OK;
    }
    *ppv = NULL;
    return E_NOINTERFACE;
}

static HRESULT STDMETHODCALLTYPE message_handler_Invoke(
    ICoreWebView2WebMessageReceivedEventHandler *This,
    ICoreWebView2 *sender, ICoreWebView2WebMessageReceivedEventArgs *args) {
    (void) sender;
    message_handler_t *h = (message_handler_t *) This;
    webview_t *w = h->owner;
    if (!w || !args) return E_POINTER;
    LPWSTR wide = NULL;
    HRESULT hr = ICoreWebView2WebMessageReceivedEventArgs_TryGetWebMessageAsString(
        args, &wide);
    if (FAILED(hr) || !wide) {
        if (wide) wv_co_task_mem_free(wide);
        return hr;
    }
    char text[NAXUI_SCHEMA_MAX_MESSAGE_BYTES];
    wide_to_utf8(wide, text, sizeof(text));
    wv_co_task_mem_free(wide);
    wv_receive_result received = WV_RECEIVE_LEGACY;
    if (w->bridge) {
        char error[WV_BRIDGE_MAX_REASON] = "";
        received = wv_bridge_receive(w->bridge, text, strlen(text), error,
                                     sizeof(error));
        if (error[0]) wv_bridge_set_last_error(w->bridge, error);
    }
    if (received == WV_RECEIVE_LEGACY) {
        int next = w->msg_tail;
        snprintf(w->messages[next], WV_MSG_MAX, "%s", text);
        w->msg_tail = (next + 1) % WV_MSG_QUEUE;
        if (w->msg_tail == w->msg_head) {
            w->msg_head = (w->msg_head + 1) % WV_MSG_QUEUE;
        }
    } else {
        process_native_requests(w);
        flush_typed_outbound(w);
    }
    return S_OK;
}

static ICoreWebView2WebMessageReceivedEventHandlerVtbl
    message_handler_vtbl = {
        message_handler_QueryInterface,
        message_handler_AddRef,
        message_handler_Release,
        message_handler_Invoke,
};

static ULONG STDMETHODCALLTYPE add_script_handler_AddRef(
    ICoreWebView2AddScriptToExecuteOnDocumentCreatedCompletedHandler *This) {
    add_script_handler_t *h = (add_script_handler_t *) This;
    return (ULONG) InterlockedIncrement(&h->ref);
}

static ULONG STDMETHODCALLTYPE add_script_handler_Release(
    ICoreWebView2AddScriptToExecuteOnDocumentCreatedCompletedHandler *This) {
    add_script_handler_t *h = (add_script_handler_t *) This;
    LONG ref = InterlockedDecrement(&h->ref);
    if (ref == 0) free(h);
    return (ULONG) ref;
}

static HRESULT STDMETHODCALLTYPE add_script_handler_QueryInterface(
    ICoreWebView2AddScriptToExecuteOnDocumentCreatedCompletedHandler *This,
    REFIID riid, void **ppv) {
    if (!ppv) return E_POINTER;
    if (IsEqualIID(riid, &IID_IUnknown) ||
        IsEqualIID(riid,
                   &IID_ICoreWebView2AddScriptToExecuteOnDocumentCreatedCompletedHandler)) {
        *ppv = This;
        return S_OK;
    }
    *ppv = NULL;
    return E_NOINTERFACE;
}

static HRESULT STDMETHODCALLTYPE add_script_handler_Invoke(
    ICoreWebView2AddScriptToExecuteOnDocumentCreatedCompletedHandler *This,
    HRESULT error_code, LPCWSTR script_id) {
    add_script_handler_t *h = (add_script_handler_t *) This;
    webview_t *w = h->owner;
    (void) script_id;
    if (!w) return S_OK;
    if (FAILED(error_code)) {
        w->failed = 1;
        set_diag_hr("AddScriptToExecuteOnDocumentCreated failed", error_code);
        return S_OK;
    }
    w->ready = 1;
    return S_OK;
}

static ICoreWebView2AddScriptToExecuteOnDocumentCreatedCompletedHandlerVtbl
    add_script_handler_vtbl = {
        add_script_handler_QueryInterface,
        add_script_handler_AddRef,
        add_script_handler_Release,
        add_script_handler_Invoke,
};

static ULONG STDMETHODCALLTYPE exec_handler_AddRef(
    ICoreWebView2ExecuteScriptCompletedHandler *This) {
    exec_handler_t *h = (exec_handler_t *) This;
    return (ULONG) InterlockedIncrement(&h->ref);
}

static ULONG STDMETHODCALLTYPE exec_handler_Release(
    ICoreWebView2ExecuteScriptCompletedHandler *This) {
    exec_handler_t *h = (exec_handler_t *) This;
    LONG ref = InterlockedDecrement(&h->ref);
    if (ref == 0) free(h);
    return (ULONG) ref;
}

static HRESULT STDMETHODCALLTYPE exec_handler_QueryInterface(
    ICoreWebView2ExecuteScriptCompletedHandler *This,
    REFIID riid, void **ppv) {
    if (!ppv) return E_POINTER;
    if (IsEqualIID(riid, &IID_IUnknown) ||
        IsEqualIID(riid, &IID_ICoreWebView2ExecuteScriptCompletedHandler)) {
        *ppv = This;
        return S_OK;
    }
    *ppv = NULL;
    return E_NOINTERFACE;
}

static HRESULT STDMETHODCALLTYPE exec_handler_Invoke(
    ICoreWebView2ExecuteScriptCompletedHandler *This,
    HRESULT error_code, LPCWSTR result_object_as_json) {
    exec_handler_t *h = (exec_handler_t *) This;
    webview_t *w = h->owner;
    if (!w) return S_OK;
    if (h->initial_probe) {
        w->initial_document_probe_inflight = 0;
        if (SUCCEEDED(error_code) && result_object_as_json &&
            wcscmp(result_object_as_json, L"\"complete\"") == 0) {
            w->initial_document_ready = 1;
            w->initial_about_blank_allowed = 0;
        }
        return S_OK;
    }
    if (h->typed) {
        if (w->typed_flushing) w->typed_flushing = 0;
        if (SUCCEEDED(error_code)) {
            if (w->bridge) wv_bridge_pop_outbound(w->bridge);
            flush_typed_outbound(w);
        } else {
            set_diag_hr("WebView2 typed outbound ExecuteScript failed",
                        error_code);
        }
        return S_OK;
    }
    if (SUCCEEDED(error_code) && result_object_as_json) {
        wide_to_utf8(result_object_as_json, w->last_eval,
                     sizeof(w->last_eval));
    }
    return S_OK;
}

static ICoreWebView2ExecuteScriptCompletedHandlerVtbl exec_handler_vtbl = {
    exec_handler_QueryInterface,
    exec_handler_AddRef,
    exec_handler_Release,
    exec_handler_Invoke,
};

static void flush_typed_outbound(webview_t *w);
static void process_native_requests(webview_t *w);
static void on_navigation_starting(webview_t *w,
                                   ICoreWebView2NavigationStartingEventArgs *args);
static void on_navigation_completed(webview_t *w,
                                    ICoreWebView2NavigationCompletedEventArgs *args);
static void on_new_window_requested(webview_t *w,
                                    ICoreWebView2NewWindowRequestedEventArgs *args);
static void on_download_starting(webview_t *w,
                                 ICoreWebView2DownloadStartingEventArgs *args);
static void on_permission_requested(webview_t *w,
                                    ICoreWebView2PermissionRequestedEventArgs *args);
static void on_web_resource_requested(webview_t *w,
                                      ICoreWebView2WebResourceRequestedEventArgs *args);
static void on_download_bytes_changed(webview_t *w, wv_download_entry *entry);
static void on_download_state_changed(webview_t *w, wv_download_entry *entry);
static void emit_page_event(webview_t *w, const char *event,
                            const char *payload_json);
static void json_quote_into(const char *text, char *out, size_t out_len);
static void set_diag(const char *text);
static void unregister_download(webview_t *w, wv_download_entry *entry);
static long long file_size_utf8(const char *path);
static void add_protocol_filters(webview_t *w);
static wv_download_entry *find_download(webview_t *w, const char *id);

enum {
    WV_HANDLER_NAV = 1,
    WV_HANDLER_NAV_COMPLETED,
    WV_HANDLER_NEW_WINDOW,
    WV_HANDLER_DOWNLOAD_START,
    WV_HANDLER_PERMISSION,
    WV_HANDLER_RESOURCE,
    WV_HANDLER_DOWNLOAD_BYTES,
    WV_HANDLER_DOWNLOAD_STATE,
    WV_HANDLER_PRINT
};

static wv_handler *wv_handler_new(const void *vtbl, const IID *iid,
                                  webview_t *owner, int kind, void *extra) {
    wv_handler *handler = (wv_handler *) calloc(1, sizeof(*handler));
    if (!handler) return NULL;
    handler->lpVtbl = vtbl;
    handler->ref = 1;
    handler->owner = owner;
    handler->kind = kind;
    handler->iid = iid;
    handler->extra = extra;
    return handler;
}

static ULONG wv_handler_release(wv_handler *handler) {
    if (!handler) return 0;
    LONG ref = InterlockedDecrement(&handler->ref);
    if (ref == 0) {
        free(handler);
        return 0;
    }
    return (ULONG) ref;
}

#define DEFINE_HANDLER_BASE(NAME, IFACE, IID_NAME)                            \
    static HRESULT STDMETHODCALLTYPE NAME##_QueryInterface(                   \
        IFACE *This, REFIID riid, void **ppv) {                               \
        if (!ppv) return E_POINTER;                                           \
        wv_handler *handler = (wv_handler *) This;                            \
        if (IsEqualIID(riid, &IID_IUnknown) ||                                \
            (handler->iid && IsEqualIID(riid, handler->iid)) ||               \
            IsEqualIID(riid, &IID_NAME)) {                                    \
            *ppv = This;                                                      \
            return S_OK;                                                      \
        }                                                                     \
        *ppv = NULL;                                                          \
        return E_NOINTERFACE;                                                 \
    }                                                                         \
    static ULONG STDMETHODCALLTYPE NAME##_AddRef(IFACE *This) {               \
        wv_handler *handler = (wv_handler *) This;                            \
        return (ULONG) InterlockedIncrement(&handler->ref);                   \
    }                                                                         \
    static ULONG STDMETHODCALLTYPE NAME##_Release(IFACE *This) {              \
        return wv_handler_release((wv_handler *) This);                       \
    }

DEFINE_HANDLER_BASE(nav, ICoreWebView2NavigationStartingEventHandler,
                    IID_ICoreWebView2NavigationStartingEventHandler)
DEFINE_HANDLER_BASE(nav_completed, ICoreWebView2NavigationCompletedEventHandler,
                    IID_ICoreWebView2NavigationCompletedEventHandler)
DEFINE_HANDLER_BASE(new_window, ICoreWebView2NewWindowRequestedEventHandler,
                    IID_ICoreWebView2NewWindowRequestedEventHandler)
DEFINE_HANDLER_BASE(download_start, ICoreWebView2DownloadStartingEventHandler,
                    IID_ICoreWebView2DownloadStartingEventHandler)
DEFINE_HANDLER_BASE(permission, ICoreWebView2PermissionRequestedEventHandler,
                    IID_ICoreWebView2PermissionRequestedEventHandler)
DEFINE_HANDLER_BASE(resource, ICoreWebView2WebResourceRequestedEventHandler,
                    IID_ICoreWebView2WebResourceRequestedEventHandler)
DEFINE_HANDLER_BASE(download_bytes, ICoreWebView2BytesReceivedChangedEventHandler,
                    IID_ICoreWebView2BytesReceivedChangedEventHandler)
DEFINE_HANDLER_BASE(download_state, ICoreWebView2StateChangedEventHandler,
                    IID_ICoreWebView2StateChangedEventHandler)
DEFINE_HANDLER_BASE(print, ICoreWebView2PrintToPdfCompletedHandler,
                    IID_ICoreWebView2PrintToPdfCompletedHandler)

static HRESULT STDMETHODCALLTYPE nav_Invoke(
    ICoreWebView2NavigationStartingEventHandler *This,
    ICoreWebView2 *sender,
    ICoreWebView2NavigationStartingEventArgs *args) {
    (void) sender;
    wv_handler *handler = (wv_handler *) This;
    if (!handler->owner) return E_POINTER;
    on_navigation_starting(handler->owner, args);
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE nav_completed_Invoke(
    ICoreWebView2NavigationCompletedEventHandler *This,
    ICoreWebView2 *sender,
    ICoreWebView2NavigationCompletedEventArgs *args) {
    (void) sender;
    wv_handler *handler = (wv_handler *) This;
    if (!handler->owner) return E_POINTER;
    on_navigation_completed(handler->owner, args);
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE new_window_Invoke(
    ICoreWebView2NewWindowRequestedEventHandler *This,
    ICoreWebView2 *sender,
    ICoreWebView2NewWindowRequestedEventArgs *args) {
    (void) sender;
    wv_handler *handler = (wv_handler *) This;
    if (!handler->owner) return E_POINTER;
    on_new_window_requested(handler->owner, args);
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE download_start_Invoke(
    ICoreWebView2DownloadStartingEventHandler *This,
    ICoreWebView2 *sender,
    ICoreWebView2DownloadStartingEventArgs *args) {
    (void) sender;
    wv_handler *handler = (wv_handler *) This;
    if (!handler->owner) return E_POINTER;
    on_download_starting(handler->owner, args);
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE permission_Invoke(
    ICoreWebView2PermissionRequestedEventHandler *This,
    ICoreWebView2 *sender,
    ICoreWebView2PermissionRequestedEventArgs *args) {
    (void) sender;
    wv_handler *handler = (wv_handler *) This;
    if (!handler->owner) return E_POINTER;
    on_permission_requested(handler->owner, args);
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE resource_Invoke(
    ICoreWebView2WebResourceRequestedEventHandler *This,
    ICoreWebView2 *sender,
    ICoreWebView2WebResourceRequestedEventArgs *args) {
    (void) sender;
    wv_handler *handler = (wv_handler *) This;
    if (!handler->owner) return E_POINTER;
    on_web_resource_requested(handler->owner, args);
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE download_bytes_Invoke(
    ICoreWebView2BytesReceivedChangedEventHandler *This,
    ICoreWebView2DownloadOperation *sender, IUnknown *args) {
    (void) sender;
    (void) args;
    wv_handler *handler = (wv_handler *) This;
    if (!handler->owner || !handler->extra) return E_POINTER;
    on_download_bytes_changed(handler->owner,
                              (wv_download_entry *) handler->extra);
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE download_state_Invoke(
    ICoreWebView2StateChangedEventHandler *This,
    ICoreWebView2DownloadOperation *sender, IUnknown *args) {
    (void) sender;
    (void) args;
    wv_handler *handler = (wv_handler *) This;
    if (!handler->owner || !handler->extra) return E_POINTER;
    on_download_state_changed(handler->owner,
                              (wv_download_entry *) handler->extra);
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE print_Invoke(
    ICoreWebView2PrintToPdfCompletedHandler *This,
    HRESULT error_code, BOOL result) {
    wv_handler *handler = (wv_handler *) This;
    webview_t *w = handler->owner;
    if (!w) return E_POINTER;
    if (FAILED(error_code) || !result) {
        char message[256];
        snprintf(message, sizeof(message),
                 "WebView2 PrintToPdf failed (HRESULT=0x%08lx)",
                 (unsigned long) error_code);
        wv_bridge_set_last_error(w->bridge, message);
        wv_bridge_respond_error(w->bridge, w->print_request_id,
                                "PRINT_FAILED", message);
    } else {
        long long bytes = file_size_utf8(w->print_path);
        char quoted_path[WV_BRIDGE_MAX_PATH * 6 + 2];
        json_quote_into(w->print_path, quoted_path, sizeof(quoted_path));
        char result_json[WV_BRIDGE_MAX_PATH * 6 + 64];
        snprintf(result_json, sizeof(result_json),
                 "{\"path\":%s,\"bytes\":%lld}", quoted_path, bytes);
        wv_bridge_respond_ok(w->bridge, w->print_request_id, result_json, NULL, 0);
        char payload[WV_BRIDGE_MAX_PATH * 6 + 64];
        snprintf(payload, sizeof(payload),
                 "{\"path\":%s,\"bytes\":%lld}", quoted_path, bytes);
        emit_page_event(w, "print.completed", payload);
    }
    w->print_pending = 0;
    w->print_request_id[0] = 0;
    w->print_path[0] = 0;
    flush_typed_outbound(w);
    return S_OK;
}

static ICoreWebView2NavigationStartingEventHandlerVtbl nav_vtbl = {
    nav_QueryInterface, nav_AddRef, nav_Release, nav_Invoke,
};
static ICoreWebView2NavigationCompletedEventHandlerVtbl nav_completed_vtbl = {
    nav_completed_QueryInterface, nav_completed_AddRef, nav_completed_Release,
    nav_completed_Invoke,
};
static ICoreWebView2NewWindowRequestedEventHandlerVtbl new_window_vtbl = {
    new_window_QueryInterface, new_window_AddRef, new_window_Release,
    new_window_Invoke,
};
static ICoreWebView2DownloadStartingEventHandlerVtbl download_start_vtbl = {
    download_start_QueryInterface, download_start_AddRef, download_start_Release,
    download_start_Invoke,
};
static ICoreWebView2PermissionRequestedEventHandlerVtbl permission_vtbl = {
    permission_QueryInterface, permission_AddRef, permission_Release,
    permission_Invoke,
};
static ICoreWebView2WebResourceRequestedEventHandlerVtbl resource_vtbl = {
    resource_QueryInterface, resource_AddRef, resource_Release, resource_Invoke,
};
static ICoreWebView2BytesReceivedChangedEventHandlerVtbl download_bytes_vtbl = {
    download_bytes_QueryInterface, download_bytes_AddRef,
    download_bytes_Release, download_bytes_Invoke,
};
static ICoreWebView2StateChangedEventHandlerVtbl download_state_vtbl = {
    download_state_QueryInterface, download_state_AddRef,
    download_state_Release, download_state_Invoke,
};
static ICoreWebView2PrintToPdfCompletedHandlerVtbl print_vtbl = {
    print_QueryInterface, print_AddRef, print_Release, print_Invoke,
};

static char *injected_script(void) {
    static char *script;
    static int initialized;
    if (initialized) return script;
    initialized = 1;
    static const char base[] =
        "window.naxui = window.naxui || {};"
        "window.naxui.post = function(s){window.chrome.webview.postMessage(String(s));};"
        "window.naxui.receive = window.naxui.receive || function(s){"
        "  window.dispatchEvent(new CustomEvent('naxui-message',{detail:String(s)}));"
        "};"
        "window.chrome.webview.addEventListener('message',function(e){"
        "  var handled=false;"
        "  if(window.naxui&&window.naxui._typed&&"
        "typeof window.naxui._typed.receive==='function'){"
        "    handled=window.naxui._typed.receive(String(e.data));"
        "  }"
        "  if(!handled&&window.naxui&&window.naxui.receive){"
        "    window.naxui.receive(String(e.data));"
        "  }"
        "});";
    static const char install[] =
        "window.naxui._typed=window.NaxUIWebView.installClient("
        "{transport:window.naxui.post});"
        "window.naxui.request=function(m,p,o){"
        "return window.naxui._typed.request(m,p,o);};"
        "window.naxui.on=function(e,h){"
        "return window.naxui._typed.on(e,h);};"
        "window.naxui.emit=function(e,p){"
        "return window.naxui._typed.emit(e,p);};"
        "window.naxui.ready=true;";
    size_t need = sizeof(base) + strlen(NAXUI_GENERATED_CLIENT_JS) +
                  sizeof(install) + 8;
    script = (char *) malloc(need);
    if (!script) return (char *) base;
    snprintf(script, need, "%s\n%s\n%s", base, NAXUI_GENERATED_CLIENT_JS,
             install);
    return script;
}

static void resize_controller(webview_t *w) {
    if (!w || !w->controller || !w->hwnd) return;
    RECT rc;
    GetClientRect(w->hwnd, &rc);
    ICoreWebView2Controller_put_Bounds(w->controller, rc);
}

static void probe_initial_document(webview_t *w) {
    if (!w || !w->ready || !w->webview ||
        w->initial_document_probe_inflight) {
        return;
    }
    exec_handler_t *eh = (exec_handler_t *) calloc(1, sizeof(*eh));
    if (!eh) {
        set_diag("out of memory allocating the WebView2 document probe");
        return;
    }
    eh->iface.lpVtbl = &exec_handler_vtbl;
    eh->ref = 1;
    eh->owner = w;
    eh->initial_probe = 1;
    w->initial_document_probe_inflight = 1;
    HRESULT hr = ICoreWebView2_ExecuteScript(
        w->webview, L"document.readyState",
        (ICoreWebView2ExecuteScriptCompletedHandler *) eh);
    exec_handler_Release(
        (ICoreWebView2ExecuteScriptCompletedHandler *) eh);
    if (FAILED(hr)) {
        w->initial_document_probe_inflight = 0;
        set_diag_hr("WebView2 initial document probe failed", hr);
    }
}

static void apply_pending(webview_t *w) {
    if (!w || !w->ready || !w->webview) return;
    int has_pending =
        (w->has_pending_url && w->pending_url[0]) ||
        (w->has_pending_html && w->pending_html[0]) ||
        (w->has_pending_eval && w->pending_eval[0]);
    if (!has_pending) return;
    if (!w->initial_document_ready) {
        probe_initial_document(w);
        return;
    }
    if (w->has_pending_url && w->pending_url[0]) {
        wchar_t wide[2048];
        utf8_to_wide(w->pending_url, wide, 2048);
        ICoreWebView2_Navigate(w->webview, wide);
        w->has_pending_url = 0;
    }
    if (w->has_pending_html && w->pending_html[0]) {
        wchar_t *wide = (wchar_t *) malloc(sizeof(wchar_t) * 262144);
        if (wide) {
            utf8_to_wide(w->pending_html, wide, 262144);
            w->internal_html_navigation = 1;
            HRESULT hr = ICoreWebView2_NavigateToString(w->webview, wide);
            if (FAILED(hr)) {
                w->internal_html_navigation = 0;
                set_diag_hr("WebView2 NavigateToString rejected", hr);
            }
            free(wide);
        }
        w->has_pending_html = 0;
    }
    if (w->has_pending_eval && w->pending_eval[0]) {
        wchar_t *wide = (wchar_t *) malloc(sizeof(wchar_t) * 8192);
        if (wide) {
            utf8_to_wide(w->pending_eval, wide, 8192);
            exec_handler_t *eh = (exec_handler_t *) calloc(1, sizeof(*eh));
            if (eh) {
                eh->iface.lpVtbl = &exec_handler_vtbl;
                eh->ref = 1;
                eh->owner = w;
                HRESULT hr = ICoreWebView2_ExecuteScript(
                    w->webview, wide,
                    (ICoreWebView2ExecuteScriptCompletedHandler *) eh);
                exec_handler_Release(
                    (ICoreWebView2ExecuteScriptCompletedHandler *) eh);
                (void) hr;
            }
            free(wide);
        }
        w->has_pending_eval = 0;
    }
}

static void json_quote_into(const char *text, char *out, size_t out_len) {
    if (!out || out_len == 0) return;
    size_t used = 0;
    if (used + 1 < out_len) out[used++] = '"';
    for (const unsigned char *cursor = (const unsigned char *) (text ? text : "");
         *cursor; cursor++) {
        char escaped[8];
        const char *piece = NULL;
        size_t piece_len = 0;
        switch (*cursor) {
        case '"': piece = "\\\""; piece_len = 2; break;
        case '\\': piece = "\\\\"; piece_len = 2; break;
        case '\b': piece = "\\b"; piece_len = 1; break;
        case '\f': piece = "\\f"; piece_len = 1; break;
        case '\n': piece = "\\n"; piece_len = 1; break;
        case '\r': piece = "\\r"; piece_len = 1; break;
        case '\t': piece = "\\t"; piece_len = 1; break;
        default:
            if (*cursor < 0x20) {
                snprintf(escaped, sizeof(escaped), "\\u%04x", *cursor);
                piece = escaped;
                piece_len = strlen(escaped);
            } else {
                escaped[0] = (char) *cursor;
                escaped[1] = 0;
                piece = escaped;
                piece_len = 1;
            }
            break;
        }
        if (used + piece_len + 2 >= out_len) break;
        memcpy(out + used, piece, piece_len);
        used += piece_len;
    }
    if (used + 1 < out_len) out[used++] = '"';
    out[used] = 0;
}

static void emit_page_event(webview_t *w, const char *event,
                            const char *payload_json) {
    if (!w || !w->bridge || !event || !payload_json) return;
    wv_bridge_emit_native_event(w->bridge, event, payload_json);
    wv_bridge_emit(w->bridge, event, payload_json);
    flush_typed_outbound(w);
}

static void emit_bridge_error(webview_t *w, const char *code,
                              const char *message) {
    char payload[1024];
    char quoted_code[256];
    char quoted_message[768];
    json_quote_into(code, quoted_code, sizeof(quoted_code));
    json_quote_into(message, quoted_message, sizeof(quoted_message));
    snprintf(payload, sizeof(payload), "{\"code\":%s,\"message\":%s}",
             quoted_code, quoted_message);
    emit_page_event(w, "bridge.error", payload);
}

static void emit_navigation_event(webview_t *w, const char *event,
                                  const char *url, const char *reason) {
    if (!w || !w->bridge || !event) return;
    char quoted_url[WV_BRIDGE_MAX_PATH * 6 + 2];
    char payload[WV_BRIDGE_MAX_PATH * 6 + WV_BRIDGE_MAX_REASON * 6 + 64];
    json_quote_into(url ? url : "", quoted_url, sizeof(quoted_url));
    if (reason) {
        char quoted_reason[WV_BRIDGE_MAX_REASON * 6 + 2];
        json_quote_into(reason, quoted_reason, sizeof(quoted_reason));
        snprintf(payload, sizeof(payload),
                 "{\"url\":%s,\"reason\":%s}", quoted_url, quoted_reason);
    } else {
        snprintf(payload, sizeof(payload), "{\"url\":%s}", quoted_url);
    }
    emit_page_event(w, event, payload);
}

static void flush_typed_outbound(webview_t *w) {
    if (!w || !w->bridge || !w->ready || !w->webview || w->typed_flushing) {
        return;
    }
    const char *message = wv_bridge_peek_outbound(w->bridge);
    if (!message) return;
    size_t message_len = strlen(message);
    char *quoted = (char *) malloc(message_len * 6 + 2);
    if (!quoted) return;
    json_quote_into(message, quoted, message_len * 6 + 2);
    size_t js_cap = strlen(quoted) * 2 + 512;
    char *js = (char *) malloc(js_cap);
    if (!js) {
        free(quoted);
        return;
    }
    snprintf(js, js_cap,
             "var handled=false;"
             "if(window.naxui&&window.naxui._typed&&"
             "typeof window.naxui._typed.receive==='function'){"
             "handled=window.naxui._typed.receive(%s);"
             "}if(!handled&&window.naxui&&window.naxui.receive){"
             "window.naxui.receive(%s);}",
             quoted, quoted);
    free(quoted);
    wchar_t *wide = (wchar_t *) calloc(strlen(js) + 1, sizeof(wchar_t));
    if (!wide) {
        free(js);
        return;
    }
    utf8_to_wide(js, wide, (int) strlen(js) + 1);
    free(js);

    exec_handler_t *eh = (exec_handler_t *) calloc(1, sizeof(*eh));
    if (!eh) {
        free(wide);
        return;
    }
    eh->iface.lpVtbl = &exec_handler_vtbl;
    eh->ref = 1;
    eh->owner = w;
    eh->typed = 1;
    w->typed_flushing = 1;
    HRESULT hr = ICoreWebView2_ExecuteScript(
        w->webview, wide,
        (ICoreWebView2ExecuteScriptCompletedHandler *) eh);
    if (FAILED(hr)) {
        w->typed_flushing = 0;
        set_diag_hr("WebView2 typed outbound ExecuteScript rejected", hr);
    }
    exec_handler_Release(
        (ICoreWebView2ExecuteScriptCompletedHandler *) eh);
    free(wide);
}

static int respond_native_ok(webview_t *w, const char *id,
                             const char *result_json) {
    char error[WV_BRIDGE_MAX_REASON] = "";
    int rc = wv_bridge_respond_ok(w->bridge, id, result_json, error,
                                  sizeof(error));
    if (rc != 0) {
        wv_bridge_set_last_error(w->bridge,
                                 error[0] ? error : "native response failed");
    }
    return rc;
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
            emit_bridge_error(w, "INVALID_REQUEST", reason);
            continue;
        }

        if (strcmp(method, "navigation.navigate") == 0) {
            char url[WV_BRIDGE_MAX_PATH] = "";
            if (!wv_bridge_get_string_field(payload, "url", url,
                                            sizeof(url)) ||
                !wv_bridge_check_url(w->bridge, url, WV_URL_NAVIGATION,
                                     reason, sizeof(reason))) {
                if (!reason[0]) {
                    snprintf(reason, sizeof(reason),
                             "navigation.navigate requires a string url");
                }
                wv_bridge_set_last_error(w->bridge, reason);
                emit_navigation_event(w, "navigation.denied", url, reason);
                wv_bridge_respond_error(w->bridge, id, "NAVIGATION_DENIED",
                                        reason);
                continue;
            }
            wchar_t wide[WV_BRIDGE_MAX_PATH];
            utf8_to_wide(url, wide, WV_BRIDGE_MAX_PATH);
            HRESULT hr = ICoreWebView2_Navigate(w->webview, wide);
            if (FAILED(hr)) {
                snprintf(reason, sizeof(reason),
                         "WebView2 rejected navigation (HRESULT=0x%08lx)",
                         (unsigned long) hr);
                wv_bridge_set_last_error(w->bridge, reason);
                emit_navigation_event(w, "navigation.denied", url, reason);
                wv_bridge_respond_error(w->bridge, id, "NAVIGATION_FAILED",
                                        reason);
                continue;
            }
            char quoted_url[WV_BRIDGE_MAX_PATH * 6 + 2];
            char result[WV_BRIDGE_MAX_PATH * 6 + 32];
            json_quote_into(url, quoted_url, sizeof(quoted_url));
            snprintf(result, sizeof(result), "{\"url\":%s}", quoted_url);
            respond_native_ok(w, id, result);
            continue;
        }

        if (strcmp(method, "download.start") == 0) {
            wv_bridge_respond_error(
                w->bridge, id, "UNSUPPORTED_PLATFORM",
                "WebView2 starts downloads only through DownloadStarting; "
                "no direct start API is available");
            continue;
        }

        if (strcmp(method, "download.cancel") == 0) {
            char download_id[WV_BRIDGE_MAX_NAME] = "";
            if (!wv_bridge_get_string_field(payload, "downloadId",
                                            download_id,
                                            sizeof(download_id))) {
                wv_bridge_respond_error(w->bridge, id, "INVALID_PARAMS",
                                        "download.cancel requires downloadId");
                continue;
            }
            wv_download_entry *entry = find_download(w, download_id);
            if (!entry || !entry->operation ||
                FAILED(ICoreWebView2DownloadOperation_Cancel(
                    entry->operation))) {
                wv_bridge_respond_error(w->bridge, id, "DOWNLOAD_NOT_FOUND",
                                        "download is not active");
                continue;
            }
            entry->cancelled = 1;
            respond_native_ok(w, id, "{\"cancelled\":true}");
            continue;
        }

        if (strcmp(method, "print.pdf") == 0) {
            if (w->print_pending) {
                wv_bridge_respond_error(w->bridge, id, "PRINT_BUSY",
                                        "another PDF print is in progress");
                continue;
            }
            char filename[512] = "";
            char destination[WV_BRIDGE_MAX_PATH] = "";
            if (!wv_bridge_get_string_field(payload, "filename", filename,
                                            sizeof(filename)) ||
                !wv_bridge_resolve_file(w->bridge, WV_RESOLVE_PRINT, filename,
                                        destination, sizeof(destination),
                                        reason, sizeof(reason))) {
                wv_bridge_respond_error(
                    w->bridge, id, "PRINT_REJECTED",
                    reason[0] ? reason : "print.pdf requires a filename");
                continue;
            }
            ICoreWebView2_7 *webview7 = NULL;
            if (FAILED(ICoreWebView2_QueryInterface(
                    w->webview, &IID_ICoreWebView2_7,
                    (void **) &webview7)) ||
                !webview7) {
                wv_bridge_respond_error(
                    w->bridge, id, "UNSUPPORTED_PLATFORM",
                    "this WebView2 runtime does not expose PrintToPdf");
                continue;
            }
            wv_handler *handler = wv_handler_new(
                &print_vtbl, &IID_ICoreWebView2PrintToPdfCompletedHandler, w,
                WV_HANDLER_PRINT, NULL);
            if (!handler) {
                ICoreWebView2_7_Release(webview7);
                wv_bridge_respond_error(w->bridge, id, "OUT_OF_MEMORY",
                                        "could not allocate the print handler");
                continue;
            }
            snprintf(w->print_request_id, sizeof(w->print_request_id), "%s",
                     id);
            snprintf(w->print_path, sizeof(w->print_path), "%s", destination);
            w->print_pending = 1;
            wchar_t wide_path[WV_BRIDGE_MAX_PATH];
            utf8_to_wide(destination, wide_path, WV_BRIDGE_MAX_PATH);
            HRESULT hr = ICoreWebView2_7_PrintToPdf(
                webview7, wide_path, NULL,
                (ICoreWebView2PrintToPdfCompletedHandler *) handler);
            wv_handler_release(handler);
            ICoreWebView2_7_Release(webview7);
            if (FAILED(hr)) {
                w->print_pending = 0;
                w->print_request_id[0] = 0;
                w->print_path[0] = 0;
                snprintf(reason, sizeof(reason),
                         "WebView2 PrintToPdf failed (HRESULT=0x%08lx)",
                         (unsigned long) hr);
                wv_bridge_set_last_error(w->bridge, reason);
                wv_bridge_respond_error(w->bridge, id, "PRINT_FAILED",
                                        reason);
            }
            continue;
        }

        if (strcmp(method, "print.dialog") == 0) {
            ICoreWebView2_16 *webview16 = NULL;
            if (FAILED(ICoreWebView2_QueryInterface(
                    w->webview, &IID_ICoreWebView2_16,
                    (void **) &webview16)) ||
                !webview16) {
                wv_bridge_respond_error(
                    w->bridge, id, "UNSUPPORTED_PLATFORM",
                    "this WebView2 runtime does not expose ShowPrintUI");
                continue;
            }
            HRESULT hr = ICoreWebView2_16_ShowPrintUI(
                webview16, COREWEBVIEW2_PRINT_DIALOG_KIND_BROWSER);
            ICoreWebView2_16_Release(webview16);
            if (FAILED(hr)) {
                wv_bridge_respond_error(
                    w->bridge, id, "PRINT_DIALOG_FAILED",
                    "WebView2 could not open the print dialog");
                continue;
            }
            respond_native_ok(w, id, "{\"started\":true}");
            continue;
        }

        if (strcmp(method, "protocol.register") == 0) {
            char scheme[64] = "";
            char root[WV_BRIDGE_MAX_PATH] = "";
            if (!wv_bridge_get_string_field(payload, "scheme", scheme,
                                            sizeof(scheme)) ||
                !wv_bridge_get_string_field(payload, "root", root,
                                            sizeof(root))) {
                wv_bridge_respond_error(
                    w->bridge, id, "INVALID_PARAMS",
                    "protocol.register requires scheme and root");
                continue;
            }
            add_protocol_filters(w);
            char quoted_scheme[512];
            char quoted_root[WV_BRIDGE_MAX_PATH * 6 + 2];
            char result[WV_BRIDGE_MAX_PATH * 6 + 512];
            json_quote_into(scheme, quoted_scheme, sizeof(quoted_scheme));
            json_quote_into(root, quoted_root, sizeof(quoted_root));
            snprintf(result, sizeof(result), "{\"scheme\":%s,\"root\":%s}",
                     quoted_scheme, quoted_root);
            respond_native_ok(w, id, result);
            continue;
        }

        wv_bridge_respond_error(w->bridge, id, "UNSUPPORTED_METHOD",
                                "native method is not implemented by Windows");
    }
    flush_typed_outbound(w);
}

static void remove_protocol_filters(webview_t *w) {
    if (!w || !w->webview || !w->bridge || !wv_bridge_configured(w->bridge)) {
        return;
    }
    int count = wv_bridge_protocol_count(w->bridge);
    for (int i = 0; i < count; i++) {
        char scheme[64] = "";
        if (!wv_bridge_protocol_scheme_at(w->bridge, i, scheme,
                                          sizeof(scheme))) {
            continue;
        }
        char pattern[96];
        snprintf(pattern, sizeof(pattern), "%s:*", scheme);
        wchar_t wide[96];
        utf8_to_wide(pattern, wide, 96);
        ICoreWebView2_RemoveWebResourceRequestedFilter(
            w->webview, wide, COREWEBVIEW2_WEB_RESOURCE_CONTEXT_ALL);
    }
}

static void add_protocol_filters(webview_t *w) {
    if (!w || !w->webview || !w->bridge || !wv_bridge_configured(w->bridge)) {
        return;
    }
    int count = wv_bridge_protocol_count(w->bridge);
    for (int i = 0; i < count; i++) {
        char scheme[64] = "";
        if (!wv_bridge_protocol_scheme_at(w->bridge, i, scheme,
                                          sizeof(scheme))) {
            continue;
        }
        char pattern[96];
        snprintf(pattern, sizeof(pattern), "%s:*", scheme);
        wchar_t wide[96];
        utf8_to_wide(pattern, wide, 96);
        HRESULT hr = ICoreWebView2_AddWebResourceRequestedFilter(
            w->webview, wide, COREWEBVIEW2_WEB_RESOURCE_CONTEXT_ALL);
        if (FAILED(hr)) {
            char message[256];
            snprintf(message, sizeof(message),
                     "WebView2 could not add a custom-scheme filter for %s "
                     "(HRESULT=0x%08lx)",
                     scheme, (unsigned long) hr);
            set_diag(message);
        }
    }
}

static int read_file_utf8(const char *path, unsigned char **out,
                          size_t *out_len) {
    *out = NULL;
    *out_len = 0;
    if (!path || !*path) return 0;
    wchar_t wide[32768];
    utf8_to_wide(path, wide, 32768);
    if (!wide[0]) return 0;
    HANDLE file = CreateFileW(wide, GENERIC_READ, FILE_SHARE_READ, NULL,
                              OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
    if (file == INVALID_HANDLE_VALUE) return 0;
    LARGE_INTEGER size;
    if (!GetFileSizeEx(file, &size) || size.QuadPart < 0 ||
        size.QuadPart > 32 * 1024 * 1024) {
        CloseHandle(file);
        return 0;
    }
    size_t length = (size_t) size.QuadPart;
    unsigned char *data = (unsigned char *) malloc(length ? length : 1);
    if (!data) {
        CloseHandle(file);
        return 0;
    }
    DWORD read = 0;
    if (length > 0 && (!ReadFile(file, data, (DWORD) length, &read, NULL) ||
                       read != length)) {
        free(data);
        CloseHandle(file);
        return 0;
    }
    CloseHandle(file);
    *out = data;
    *out_len = length;
    return 1;
}

static long long file_size_utf8(const char *path) {
    if (!path || !*path) return -1;
    wchar_t wide[32768];
    utf8_to_wide(path, wide, 32768);
    if (!wide[0]) return -1;
    HANDLE file = CreateFileW(wide, GENERIC_READ, FILE_SHARE_READ, NULL,
                              OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
    if (file == INVALID_HANDLE_VALUE) return -1;
    LARGE_INTEGER size;
    if (!GetFileSizeEx(file, &size) || size.QuadPart < 0) {
        CloseHandle(file);
        return -1;
    }
    CloseHandle(file);
    return (long long) size.QuadPart;
}

static int protocol_path_from_uri(const char *uri, char *out, size_t out_len) {
    if (!uri || !out || out_len == 0) return 0;
    const char *scheme_end = strstr(uri, "://");
    if (!scheme_end) return 0;
    const char *authority = scheme_end + 3;
    const char *path = strchr(authority, '/');
    if (!path) {
        snprintf(out, out_len, "/");
        return 1;
    }
    size_t length = strcspn(path, "?#");
    if (length + 1 > out_len) return 0;
    memcpy(out, path, length);
    out[length] = 0;
    return 1;
}

static void download_filename_from_uri(const char *uri, char *out,
                                       size_t out_len) {
    if (!out || out_len == 0) return;
    out[0] = 0;
    if (!uri || !*uri) {
        snprintf(out, out_len, "download.bin");
        return;
    }
    size_t length = strcspn(uri, "?#");
    size_t start = length;
    while (start > 0 && uri[start - 1] != '/' && uri[start - 1] != '\\') {
        start--;
    }
    size_t candidate_len = length - start;
    if (candidate_len == 0 || candidate_len + 1 > out_len) {
        snprintf(out, out_len, "download.bin");
        return;
    }
    char candidate[512];
    if (candidate_len >= sizeof(candidate)) {
        snprintf(out, out_len, "download.bin");
        return;
    }
    memcpy(candidate, uri + start, candidate_len);
    candidate[candidate_len] = 0;
    if (!wv_test_safe_filename(candidate)) {
        snprintf(out, out_len, "download.bin");
        return;
    }
    snprintf(out, out_len, "%s", candidate);
}

static void unregister_download(webview_t *w, wv_download_entry *entry) {
    if (!entry) return;
    entry->active = 0;
    if (entry->operation && entry->bytes_token_set) {
        ICoreWebView2DownloadOperation_remove_BytesReceivedChanged(
            entry->operation, entry->bytes_token);
        entry->bytes_token_set = 0;
    }
    if (entry->operation && entry->state_token_set) {
        ICoreWebView2DownloadOperation_remove_StateChanged(
            entry->operation, entry->state_token);
        entry->state_token_set = 0;
    }
    if (entry->bytes_handler) {
        wv_handler_release(entry->bytes_handler);
        entry->bytes_handler = NULL;
    }
    if (entry->state_handler) {
        wv_handler_release(entry->state_handler);
        entry->state_handler = NULL;
    }
    if (entry->operation) {
        ICoreWebView2DownloadOperation_Release(entry->operation);
        entry->operation = NULL;
    }
    entry->id[0] = 0;
    entry->uri[0] = 0;
    entry->path[0] = 0;
    entry->total_bytes = 0;
    entry->received_bytes = 0;
    entry->cancelled = 0;
    entry->sequence = 0;
    if (w) flush_typed_outbound(w);
}

static wv_download_entry *find_download(webview_t *w, const char *id) {
    if (!w || !id) return NULL;
    for (int i = 0; i < WV_DOWNLOAD_MAX; i++) {
        if (w->downloads[i].active &&
            strcmp(w->downloads[i].id, id) == 0) {
            return &w->downloads[i];
        }
    }
    return NULL;
}

static wv_download_entry *find_free_download(webview_t *w) {
    if (!w) return NULL;
    for (int i = 0; i < WV_DOWNLOAD_MAX; i++) {
        if (!w->downloads[i].active) return &w->downloads[i];
    }
    return NULL;
}

static void on_download_bytes_changed(webview_t *w, wv_download_entry *entry) {
    if (!w || !entry || !entry->active || !entry->operation) return;
    INT64 received = 0;
    if (FAILED(ICoreWebView2DownloadOperation_get_BytesReceived(
                   entry->operation, &received))) {
        return;
    }
    entry->received_bytes = received;
    long long max_bytes = wv_bridge_max_download_bytes(w->bridge);
    if (max_bytes > 0 && received > max_bytes) {
        entry->cancelled = 1;
        ICoreWebView2DownloadOperation_Cancel(entry->operation);
        char payload[512];
        char quoted_id[96];
        json_quote_into(entry->id, quoted_id, sizeof(quoted_id));
        snprintf(payload, sizeof(payload),
                 "{\"downloadId\":%s,\"code\":\"DOWNLOAD_TOO_LARGE\","
                 "\"message\":\"download exceeds maxBytes\"}",
                 quoted_id);
        emit_page_event(w, "download.error", payload);
        unregister_download(w, entry);
        return;
    }
    char payload[256];
    char quoted_id[96];
    json_quote_into(entry->id, quoted_id, sizeof(quoted_id));
    snprintf(payload, sizeof(payload),
             "{\"downloadId\":%s,\"receivedBytes\":%lld,\"totalBytes\":%lld}",
             quoted_id, (long long) received, entry->total_bytes);
    emit_page_event(w, "download.progress", payload);
}

static void on_download_state_changed(webview_t *w, wv_download_entry *entry) {
    if (!w || !entry || !entry->active || !entry->operation) return;
    COREWEBVIEW2_DOWNLOAD_STATE state = COREWEBVIEW2_DOWNLOAD_STATE_IN_PROGRESS;
    if (FAILED(ICoreWebView2DownloadOperation_get_State(
                   entry->operation, &state))) {
        return;
    }
    if (state == COREWEBVIEW2_DOWNLOAD_STATE_COMPLETED) {
        INT64 bytes = 0;
        ICoreWebView2DownloadOperation_get_BytesReceived(entry->operation,
                                                        &bytes);
        char quoted_id[96];
        char quoted_path[WV_BRIDGE_MAX_PATH * 6 + 2];
        json_quote_into(entry->id, quoted_id, sizeof(quoted_id));
        json_quote_into(entry->path, quoted_path, sizeof(quoted_path));
        char payload[WV_BRIDGE_MAX_PATH * 6 + 256];
        snprintf(payload, sizeof(payload),
                 "{\"downloadId\":%s,\"path\":%s,\"bytes\":%lld}",
                 quoted_id, quoted_path, (long long) bytes);
        emit_page_event(w, "download.completed", payload);
        unregister_download(w, entry);
        return;
    }
    if (state == COREWEBVIEW2_DOWNLOAD_STATE_INTERRUPTED) {
        char quoted_id[96];
        json_quote_into(entry->id, quoted_id, sizeof(quoted_id));
        char payload[512];
        if (entry->cancelled) {
            snprintf(payload, sizeof(payload),
                     "{\"downloadId\":%s}", quoted_id);
            emit_page_event(w, "download.cancelled", payload);
        } else {
            COREWEBVIEW2_DOWNLOAD_INTERRUPT_REASON reason =
                COREWEBVIEW2_DOWNLOAD_INTERRUPT_REASON_NONE;
            ICoreWebView2DownloadOperation_get_InterruptReason(
                entry->operation, &reason);
            snprintf(payload, sizeof(payload),
                     "{\"downloadId\":%s,\"code\":\"DOWNLOAD_FAILED\","
                     "\"message\":\"WebView2 download was interrupted "
                     "(reason=%d)\"}",
                     quoted_id, (int) reason);
            emit_page_event(w, "download.error", payload);
        }
        unregister_download(w, entry);
    }
}

static void on_navigation_starting(webview_t *w,
                                   ICoreWebView2NavigationStartingEventArgs *args) {
    if (!w || !args) return;
    LPWSTR wide_uri = NULL;
    if (FAILED(ICoreWebView2NavigationStartingEventArgs_get_Uri(args,
                                                                &wide_uri)) ||
        !wide_uri) {
        ICoreWebView2NavigationStartingEventArgs_put_Cancel(args, TRUE);
        emit_bridge_error(w, "NAVIGATION_DENIED",
                          "WebView2 provided no navigation URL");
        return;
    }
    char url[WV_BRIDGE_MAX_PATH] = "";
    wide_to_utf8(wide_uri, url, sizeof(url));
    wv_co_task_mem_free(wide_uri);
    if (w->internal_html_navigation) {
        w->internal_html_navigation = 0;
        emit_navigation_event(w, "navigation.allowed", url, NULL);
        return;
    }
    if (!w->initial_document_ready && w->initial_about_blank_allowed &&
        strcmp(url, "about:blank") == 0) {
        w->initial_about_blank_allowed = 0;
        emit_navigation_event(w, "navigation.allowed", url, NULL);
        return;
    }
    if (!w->bridge || !wv_bridge_configured(w->bridge)) {
        ICoreWebView2NavigationStartingEventArgs_put_Cancel(args, TRUE);
        char policy_error[WV_BRIDGE_MAX_REASON];
        snprintf(policy_error, sizeof(policy_error),
                 "navigation policy is not configured for %s", url);
        wv_bridge_set_last_error(w->bridge, policy_error);
        char quoted_url[WV_BRIDGE_MAX_PATH * 6 + 2];
        char quoted_reason[512];
        json_quote_into(url, quoted_url, sizeof(quoted_url));
        json_quote_into("navigation policy is not configured", quoted_reason,
                        sizeof(quoted_reason));
        char payload[WV_BRIDGE_MAX_PATH * 6 + 600];
        snprintf(payload, sizeof(payload),
                 "{\"url\":%s,\"reason\":%s}", quoted_url, quoted_reason);
        emit_page_event(w, "navigation.denied", payload);
        return;
    }
    char reason[WV_BRIDGE_MAX_REASON] = "";
    if (!wv_bridge_check_url(w->bridge, url, WV_URL_NAVIGATION, reason,
                             sizeof(reason))) {
        ICoreWebView2NavigationStartingEventArgs_put_Cancel(args, TRUE);
        wv_bridge_set_last_error(w->bridge, reason);
        char quoted_url[WV_BRIDGE_MAX_PATH * 6 + 2];
        char quoted_reason[WV_BRIDGE_MAX_REASON * 6 + 2];
        json_quote_into(url, quoted_url, sizeof(quoted_url));
        json_quote_into(reason, quoted_reason, sizeof(quoted_reason));
        char payload[WV_BRIDGE_MAX_PATH * 6 + WV_BRIDGE_MAX_REASON * 6 + 64];
        snprintf(payload, sizeof(payload),
                 "{\"url\":%s,\"reason\":%s}", quoted_url, quoted_reason);
        emit_page_event(w, "navigation.denied", payload);
        return;
    }
    char quoted_url[WV_BRIDGE_MAX_PATH * 6 + 2];
    json_quote_into(url, quoted_url, sizeof(quoted_url));
    char payload[WV_BRIDGE_MAX_PATH * 6 + 32];
    snprintf(payload, sizeof(payload), "{\"url\":%s}", quoted_url);
    emit_page_event(w, "navigation.allowed", payload);
}

static void on_navigation_completed(webview_t *w,
                                    ICoreWebView2NavigationCompletedEventArgs *args) {
    (void) args;
    if (!w) return;
    w->initial_document_ready = 1;
    w->initial_about_blank_allowed = 0;
    w->internal_html_navigation = 0;
}

static void on_new_window_requested(webview_t *w,
                                    ICoreWebView2NewWindowRequestedEventArgs *args) {
    if (!w || !args) return;
    LPWSTR wide_uri = NULL;
    ICoreWebView2NewWindowRequestedEventArgs_put_Handled(args, TRUE);
    if (FAILED(ICoreWebView2NewWindowRequestedEventArgs_get_Uri(
            args, &wide_uri)) ||
        !wide_uri) {
        emit_bridge_error(w, "NEW_WINDOW_DENIED",
                          "WebView2 provided no new-window URL");
        return;
    }
    char url[WV_BRIDGE_MAX_PATH] = "";
    wide_to_utf8(wide_uri, url, sizeof(url));
    wv_co_task_mem_free(wide_uri);
    char reason[WV_BRIDGE_MAX_REASON] = "";
    int allowed = w->bridge &&
                  wv_bridge_check_url(w->bridge, url, WV_URL_EXTERNAL,
                                      reason, sizeof(reason));
    if (allowed) {
        wchar_t wide[WV_BRIDGE_MAX_PATH];
        utf8_to_wide(url, wide, WV_BRIDGE_MAX_PATH);
        HINSTANCE opened = ShellExecuteW(NULL, L"open", wide, NULL, NULL,
                                         SW_SHOWNORMAL);
        allowed = (INT_PTR) opened > 32;
        if (!allowed) {
            snprintf(reason, sizeof(reason),
                     "the operating system could not open the external URL");
        }
    }
    if (!allowed) {
        wv_bridge_set_last_error(w->bridge,
                                 reason[0] ? reason
                                           : "new-window policy is not configured");
    }
    char quoted_url[WV_BRIDGE_MAX_PATH * 6 + 2];
    json_quote_into(url, quoted_url, sizeof(quoted_url));
    char payload[WV_BRIDGE_MAX_PATH * 6 + 64];
    snprintf(payload, sizeof(payload),
             "{\"url\":%s,\"opened\":%s}", quoted_url,
             allowed ? "true" : "false");
    emit_page_event(w, "navigation.external", payload);
    if (!allowed) {
        char quoted_reason[WV_BRIDGE_MAX_REASON * 6 + 2];
        json_quote_into(reason, quoted_reason, sizeof(quoted_reason));
        char denied[WV_BRIDGE_MAX_PATH * 6 + WV_BRIDGE_MAX_REASON * 6 + 64];
        snprintf(denied, sizeof(denied),
                 "{\"url\":%s,\"reason\":%s}", quoted_url, quoted_reason);
        emit_page_event(w, "navigation.denied", denied);
    }
}

static void on_download_starting(webview_t *w,
                                 ICoreWebView2DownloadStartingEventArgs *args) {
    if (!w || !args) return;
    ICoreWebView2DownloadOperation *operation = NULL;
    if (FAILED(ICoreWebView2DownloadStartingEventArgs_get_DownloadOperation(
            args, &operation)) ||
        !operation) {
        ICoreWebView2DownloadStartingEventArgs_put_Cancel(args, TRUE);
        ICoreWebView2DownloadStartingEventArgs_put_Handled(args, TRUE);
        emit_bridge_error(w, "DOWNLOAD_REJECTED",
                          "WebView2 provided no download operation");
        return;
    }
    unsigned long long sequence = ++w->download_sequence;
    char id[64];
    snprintf(id, sizeof(id), "d-%llu", sequence);
    char quoted_id[128];
    json_quote_into(id, quoted_id, sizeof(quoted_id));
    LPWSTR wide_uri = NULL;
    char url[WV_BRIDGE_MAX_PATH] = "";
    if (SUCCEEDED(ICoreWebView2DownloadOperation_get_Uri(operation,
                                                         &wide_uri)) &&
        wide_uri) {
        wide_to_utf8(wide_uri, url, sizeof(url));
        wv_co_task_mem_free(wide_uri);
    }
    char reason[WV_BRIDGE_MAX_REASON] = "";
    if (!w->bridge || !wv_bridge_configured(w->bridge) ||
        !wv_bridge_check_download_url(w->bridge, url, reason,
                                      sizeof(reason))) {
        ICoreWebView2DownloadStartingEventArgs_put_Cancel(args, TRUE);
        ICoreWebView2DownloadStartingEventArgs_put_Handled(args, TRUE);
        wv_bridge_set_last_error(w->bridge,
                                 reason[0] ? reason
                                           : "download policy is not configured");
        char quoted_reason[WV_BRIDGE_MAX_REASON * 6 + 2];
        json_quote_into(reason[0] ? reason
                                  : "download policy is not configured",
                        quoted_reason, sizeof(quoted_reason));
        char payload[512];
        snprintf(payload, sizeof(payload),
                 "{\"downloadId\":%s,\"code\":\"DOWNLOAD_ORIGIN_DENIED\","
                 "\"message\":%s}",
                 quoted_id, quoted_reason);
        emit_page_event(w, "download.error", payload);
        ICoreWebView2DownloadOperation_Release(operation);
        return;
    }
    char filename[512] = "";
    download_filename_from_uri(url, filename, sizeof(filename));
    char path[WV_BRIDGE_MAX_PATH] = "";
    if (!wv_bridge_resolve_file(w->bridge, WV_RESOLVE_DOWNLOAD, filename,
                                path, sizeof(path), reason,
                                sizeof(reason))) {
        ICoreWebView2DownloadStartingEventArgs_put_Cancel(args, TRUE);
        ICoreWebView2DownloadStartingEventArgs_put_Handled(args, TRUE);
        wv_bridge_set_last_error(w->bridge, reason);
        char quoted_reason[WV_BRIDGE_MAX_REASON * 6 + 2];
        json_quote_into(reason, quoted_reason, sizeof(quoted_reason));
        char payload[512];
        snprintf(payload, sizeof(payload),
                 "{\"downloadId\":%s,\"code\":\"DOWNLOAD_REJECTED\","
                 "\"message\":%s}",
                 quoted_id, quoted_reason);
        emit_page_event(w, "download.error", payload);
        ICoreWebView2DownloadOperation_Release(operation);
        return;
    }
    INT64 total = 0;
    ICoreWebView2DownloadOperation_get_TotalBytesToReceive(operation, &total);
    long long max_bytes = wv_bridge_max_download_bytes(w->bridge);
    if (max_bytes > 0 && total > max_bytes) {
        ICoreWebView2DownloadStartingEventArgs_put_Cancel(args, TRUE);
        ICoreWebView2DownloadStartingEventArgs_put_Handled(args, TRUE);
        char payload[512];
        snprintf(payload, sizeof(payload),
                 "{\"downloadId\":%s,\"code\":\"DOWNLOAD_TOO_LARGE\","
                 "\"message\":\"download exceeds maxBytes\"}",
                 quoted_id);
        emit_page_event(w, "download.error", payload);
        ICoreWebView2DownloadOperation_Release(operation);
        return;
    }
    wv_download_entry *entry = find_free_download(w);
    if (!entry) {
        ICoreWebView2DownloadStartingEventArgs_put_Cancel(args, TRUE);
        ICoreWebView2DownloadStartingEventArgs_put_Handled(args, TRUE);
        char payload[512];
        snprintf(payload, sizeof(payload),
                 "{\"downloadId\":%s,\"code\":\"DOWNLOAD_QUEUE_FULL\","
                 "\"message\":\"download tracker is full\"}",
                 quoted_id);
        emit_page_event(w, "download.error", payload);
        ICoreWebView2DownloadOperation_Release(operation);
        return;
    }
    memset(entry, 0, sizeof(*entry));
    snprintf(entry->id, sizeof(entry->id), "%s", id);
    snprintf(entry->uri, sizeof(entry->uri), "%s", url);
    snprintf(entry->path, sizeof(entry->path), "%s", path);
    entry->total_bytes = (long long) total;
    entry->operation = operation;
    entry->active = 1;
    wchar_t wide_path[WV_BRIDGE_MAX_PATH];
    utf8_to_wide(path, wide_path, WV_BRIDGE_MAX_PATH);
    ICoreWebView2DownloadStartingEventArgs_put_ResultFilePath(args,
                                                              wide_path);
    ICoreWebView2DownloadStartingEventArgs_put_Handled(args, TRUE);
    entry->bytes_handler = wv_handler_new(
        &download_bytes_vtbl, &IID_ICoreWebView2BytesReceivedChangedEventHandler,
        w, WV_HANDLER_DOWNLOAD_BYTES, entry);
    if (entry->bytes_handler) {
        EventRegistrationToken token;
        if (SUCCEEDED(ICoreWebView2DownloadOperation_add_BytesReceivedChanged(
                operation,
                (ICoreWebView2BytesReceivedChangedEventHandler *)
                    entry->bytes_handler,
                &token))) {
            entry->bytes_token = token;
            entry->bytes_token_set = 1;
        } else {
            wv_handler_release(entry->bytes_handler);
            entry->bytes_handler = NULL;
        }
    }
    entry->state_handler = wv_handler_new(
        &download_state_vtbl, &IID_ICoreWebView2StateChangedEventHandler, w,
        WV_HANDLER_DOWNLOAD_STATE, entry);
    if (entry->state_handler) {
        EventRegistrationToken token;
        if (SUCCEEDED(ICoreWebView2DownloadOperation_add_StateChanged(
                operation,
                (ICoreWebView2StateChangedEventHandler *) entry->state_handler,
                &token))) {
            entry->state_token = token;
            entry->state_token_set = 1;
        } else {
            wv_handler_release(entry->state_handler);
            entry->state_handler = NULL;
        }
    }
    char quoted_url[WV_BRIDGE_MAX_PATH * 6 + 2];
    char quoted_path[WV_BRIDGE_MAX_PATH * 6 + 2];
    json_quote_into(url, quoted_url, sizeof(quoted_url));
    json_quote_into(path, quoted_path, sizeof(quoted_path));
    char payload[WV_BRIDGE_MAX_PATH * 12 + 256];
    snprintf(payload, sizeof(payload),
             "{\"downloadId\":%s,\"url\":%s,\"path\":%s,\"totalBytes\":%lld}",
             quoted_id, quoted_url, quoted_path, (long long) total);
    emit_page_event(w, "download.started", payload);
}

static const char *permission_name(COREWEBVIEW2_PERMISSION_KIND kind) {
    switch (kind) {
    case COREWEBVIEW2_PERMISSION_KIND_MICROPHONE: return "microphone";
    case COREWEBVIEW2_PERMISSION_KIND_CAMERA: return "camera";
    case COREWEBVIEW2_PERMISSION_KIND_GEOLOCATION: return "geolocation";
    case COREWEBVIEW2_PERMISSION_KIND_NOTIFICATIONS: return "notifications";
    case COREWEBVIEW2_PERMISSION_KIND_CLIPBOARD_READ: return "clipboard-read";
    case COREWEBVIEW2_PERMISSION_KIND_OTHER_SENSORS: return "other-sensors";
    case COREWEBVIEW2_PERMISSION_KIND_MULTIPLE_AUTOMATIC_DOWNLOADS:
        return "multiple-automatic-downloads";
    case COREWEBVIEW2_PERMISSION_KIND_FILE_READ_WRITE: return "file-read-write";
    case COREWEBVIEW2_PERMISSION_KIND_AUTOPLAY: return "autoplay";
    case COREWEBVIEW2_PERMISSION_KIND_LOCAL_FONTS: return "local-fonts";
    case COREWEBVIEW2_PERMISSION_KIND_MIDI_SYSTEM_EXCLUSIVE_MESSAGES:
        return "midi-system-exclusive-messages";
    case COREWEBVIEW2_PERMISSION_KIND_WINDOW_MANAGEMENT:
        return "window-management";
    case COREWEBVIEW2_PERMISSION_KIND_PERSISTENT_STORAGE:
        return "persistent-storage";
    default: return "unknown";
    }
}

static void on_permission_requested(
    webview_t *w, ICoreWebView2PermissionRequestedEventArgs *args) {
    if (!w || !args) return;
    COREWEBVIEW2_PERMISSION_KIND kind =
        COREWEBVIEW2_PERMISSION_KIND_UNKNOWN_PERMISSION;
    ICoreWebView2PermissionRequestedEventArgs_get_PermissionKind(args, &kind);
    const char *permission = permission_name(kind);
    int allow = w->bridge && wv_bridge_check_permission(w->bridge, permission);
    ICoreWebView2PermissionRequestedEventArgs_put_State(
        args, allow ? COREWEBVIEW2_PERMISSION_STATE_ALLOW
                    : COREWEBVIEW2_PERMISSION_STATE_DENY);
    char quoted_permission[128];
    json_quote_into(permission, quoted_permission, sizeof(quoted_permission));
    char payload[256];
    snprintf(payload, sizeof(payload),
             "{\"permission\":%s,\"decision\":\"%s\"}",
             quoted_permission, allow ? "allow" : "deny");
    emit_page_event(w, "permission.decided", payload);
}

static void respond_resource(webview_t *w,
                             ICoreWebView2WebResourceRequestedEventArgs *args,
                             IStream *content, int status,
                             const wchar_t *reason) {
    if (!w || !args || !w->environment) return;
    ICoreWebView2WebResourceResponse *response = NULL;
    HRESULT hr = ICoreWebView2Environment_CreateWebResourceResponse(
        w->environment, content, status, reason, NULL, &response);
    if (FAILED(hr) || !response) return;
    ICoreWebView2WebResourceRequestedEventArgs_put_Response(args, response);
    ICoreWebView2WebResourceResponse_Release(response);
}

static void on_web_resource_requested(
    webview_t *w, ICoreWebView2WebResourceRequestedEventArgs *args) {
    if (!w || !args) return;
    ICoreWebView2WebResourceRequest *request = NULL;
    if (FAILED(ICoreWebView2WebResourceRequestedEventArgs_get_Request(
            args, &request)) ||
        !request) {
        emit_page_event(w, "protocol.request",
                       "{\"scheme\":\"\",\"path\":\"\",\"status\":\"denied\"}");
        respond_resource(w, args, NULL, 403, L"Forbidden");
        return;
    }
    LPWSTR wide_uri = NULL;
    if (FAILED(ICoreWebView2WebResourceRequest_get_Uri(request, &wide_uri)) ||
        !wide_uri) {
        ICoreWebView2WebResourceRequest_Release(request);
        emit_page_event(w, "protocol.request",
                       "{\"scheme\":\"\",\"path\":\"\",\"status\":\"denied\"}");
        respond_resource(w, args, NULL, 403, L"Forbidden");
        return;
    }
    char uri[WV_BRIDGE_MAX_PATH] = "";
    wide_to_utf8(wide_uri, uri, sizeof(uri));
    wv_co_task_mem_free(wide_uri);
    ICoreWebView2WebResourceRequest_Release(request);
    const char *colon = strchr(uri, ':');
    char scheme[64] = "";
    if (colon && (size_t) (colon - uri) < sizeof(scheme)) {
        size_t length = (size_t) (colon - uri);
        memcpy(scheme, uri, length);
        scheme[length] = 0;
    }
    char url_path[WV_BRIDGE_MAX_PATH] = "";
    protocol_path_from_uri(uri, url_path, sizeof(url_path));
    char quoted_scheme[256];
    char quoted_path[WV_BRIDGE_MAX_PATH * 6 + 2];
    json_quote_into(scheme, quoted_scheme, sizeof(quoted_scheme));
    json_quote_into(url_path, quoted_path, sizeof(quoted_path));
    char reason[WV_BRIDGE_MAX_REASON] = "";
    char resolved[WV_BRIDGE_MAX_PATH] = "";
    if (!w->bridge ||
        !wv_bridge_resolve_protocol_path(w->bridge, scheme, url_path,
                                         resolved, sizeof(resolved), reason,
                                         sizeof(reason))) {
        wv_bridge_set_last_error(w->bridge,
                                 reason[0] ? reason
                                           : "protocol scheme is not allowlisted");
        char quoted_reason[WV_BRIDGE_MAX_REASON * 6 + 2];
        json_quote_into(reason[0] ? reason
                                  : "protocol scheme is not allowlisted",
                        quoted_reason, sizeof(quoted_reason));
        char payload[WV_BRIDGE_MAX_PATH * 6 + 600];
        snprintf(payload, sizeof(payload),
                 "{\"scheme\":%s,\"path\":%s,\"status\":\"denied\","
                 "\"reason\":%s}",
                 quoted_scheme, quoted_path, quoted_reason);
        emit_page_event(w, "protocol.request", payload);
        respond_resource(w, args, NULL, 403, L"Forbidden");
        return;
    }
    unsigned char *data = NULL;
    size_t data_len = 0;
    if (!read_file_utf8(resolved, &data, &data_len)) {
        char payload[WV_BRIDGE_MAX_PATH * 6 + 256];
        snprintf(payload, sizeof(payload),
                 "{\"scheme\":%s,\"path\":%s,\"status\":\"not-found\"}",
                 quoted_scheme, quoted_path);
        emit_page_event(w, "protocol.request", payload);
        respond_resource(w, args, NULL, 404, L"Not Found");
        return;
    }
    IStream *stream = SHCreateMemStream(data, (UINT) data_len);
    free(data);
    if (!stream) {
        char payload[WV_BRIDGE_MAX_PATH * 6 + 256];
        snprintf(payload, sizeof(payload),
                 "{\"scheme\":%s,\"path\":%s,\"status\":\"error\"}",
                 quoted_scheme, quoted_path);
        emit_page_event(w, "protocol.request", payload);
        respond_resource(w, args, NULL, 500, L"Internal Server Error");
        return;
    }
    respond_resource(w, args, stream, 200, L"OK");
    IStream_Release(stream);
    char payload[WV_BRIDGE_MAX_PATH * 6 + 256];
    snprintf(payload, sizeof(payload),
             "{\"scheme\":%s,\"path\":%s,\"status\":\"served\"}",
             quoted_scheme, quoted_path);
    emit_page_event(w, "protocol.request", payload);
}

static HRESULT STDMETHODCALLTYPE controller_handler_Invoke(
    ICoreWebView2CreateCoreWebView2ControllerCompletedHandler *This,
    HRESULT error_code, ICoreWebView2Controller *result) {
    controller_handler_t *h = (controller_handler_t *) This;
    webview_t *w = h->owner;
    if (FAILED(error_code) || !result) {
        w->failed = 1;
        set_diag_hr("WebView2 controller creation failed", error_code);
        return error_code;
    }
    w->controller = result;
    ICoreWebView2Controller_AddRef(result);
    HRESULT hr = ICoreWebView2Controller_get_CoreWebView2(result, &w->webview);
    if (FAILED(hr) || !w->webview) {
        w->failed = 1;
        set_diag_hr("ICoreWebView2Controller::get_CoreWebView2 failed", hr);
        return hr;
    }

    w->initial_about_blank_allowed = 1;
    ICoreWebView2Controller_put_IsVisible(result, TRUE);
    resize_controller(w);

    if (!w->bridge) {
        w->bridge = wv_bridge_new();
        if (w->bridge) wv_bridge_set_platform(w->bridge, "windows");
    }
    if (w->bridge) {
        w->nav_handler = wv_handler_new(
            &nav_vtbl, &IID_ICoreWebView2NavigationStartingEventHandler, w,
            WV_HANDLER_NAV, NULL);
        if (w->nav_handler) {
            EventRegistrationToken token;
            if (SUCCEEDED(ICoreWebView2_add_NavigationStarting(
                    w->webview,
                    (ICoreWebView2NavigationStartingEventHandler *)
                        w->nav_handler,
                    &token))) {
                w->nav_token = token;
                w->nav_token_set = 1;
            }
        }
        w->nav_completed_handler = wv_handler_new(
            &nav_completed_vtbl,
            &IID_ICoreWebView2NavigationCompletedEventHandler, w,
            WV_HANDLER_NAV_COMPLETED, NULL);
        if (w->nav_completed_handler) {
            EventRegistrationToken token;
            if (SUCCEEDED(ICoreWebView2_add_NavigationCompleted(
                    w->webview,
                    (ICoreWebView2NavigationCompletedEventHandler *)
                        w->nav_completed_handler,
                    &token))) {
                w->nav_completed_token = token;
                w->nav_completed_token_set = 1;
            }
        }
        w->new_window_handler = wv_handler_new(
            &new_window_vtbl, &IID_ICoreWebView2NewWindowRequestedEventHandler,
            w, WV_HANDLER_NEW_WINDOW, NULL);
        if (w->new_window_handler) {
            EventRegistrationToken token;
            if (SUCCEEDED(ICoreWebView2_add_NewWindowRequested(
                    w->webview,
                    (ICoreWebView2NewWindowRequestedEventHandler *)
                        w->new_window_handler,
                    &token))) {
                w->new_window_token = token;
                w->new_window_token_set = 1;
            }
        }
        w->permission_handler = wv_handler_new(
            &permission_vtbl,
            &IID_ICoreWebView2PermissionRequestedEventHandler, w,
            WV_HANDLER_PERMISSION, NULL);
        if (w->permission_handler) {
            EventRegistrationToken token;
            if (SUCCEEDED(ICoreWebView2_add_PermissionRequested(
                    w->webview,
                    (ICoreWebView2PermissionRequestedEventHandler *)
                        w->permission_handler,
                    &token))) {
                w->permission_token = token;
                w->permission_token_set = 1;
            }
        }
        w->resource_handler = wv_handler_new(
            &resource_vtbl,
            &IID_ICoreWebView2WebResourceRequestedEventHandler, w,
            WV_HANDLER_RESOURCE, NULL);
        if (w->resource_handler) {
            EventRegistrationToken token;
            if (SUCCEEDED(ICoreWebView2_add_WebResourceRequested(
                    w->webview,
                    (ICoreWebView2WebResourceRequestedEventHandler *)
                        w->resource_handler,
                    &token))) {
                w->resource_token = token;
                w->resource_token_set = 1;
            }
        }
        ICoreWebView2_4 *webview4 = NULL;
        if (SUCCEEDED(ICoreWebView2_QueryInterface(
                w->webview, &IID_ICoreWebView2_4, (void **) &webview4)) &&
            webview4) {
            w->download_handler = wv_handler_new(
                &download_start_vtbl,
                &IID_ICoreWebView2DownloadStartingEventHandler, w,
                WV_HANDLER_DOWNLOAD_START, NULL);
            if (w->download_handler) {
                EventRegistrationToken token;
                if (SUCCEEDED(ICoreWebView2_4_add_DownloadStarting(
                        webview4,
                        (ICoreWebView2DownloadStartingEventHandler *)
                            w->download_handler,
                        &token))) {
                    w->download_token = token;
                    w->download_token_set = 1;
                }
            }
            ICoreWebView2_4_Release(webview4);
        }
        add_protocol_filters(w);
    }

    message_handler_t *mh = (message_handler_t *) calloc(1, sizeof(*mh));
    if (mh) {
        mh->iface.lpVtbl = &message_handler_vtbl;
        mh->ref = 1;
        mh->owner = w;
        w->message_handler =
            (ICoreWebView2WebMessageReceivedEventHandler *) mh;
        EventRegistrationToken token;
        if (SUCCEEDED(ICoreWebView2_add_WebMessageReceived(
                w->webview,
                (ICoreWebView2WebMessageReceivedEventHandler *) mh, &token))) {
            w->message_token = token;
            w->message_token_set = 1;
        }
    }

    char *script_text = injected_script();
    wchar_t *script_wide = script_text
        ? (wchar_t *) calloc(strlen(script_text) + 1, sizeof(wchar_t))
        : NULL;
    if (script_wide) {
        utf8_to_wide(script_text, script_wide,
                     (int) strlen(script_text) + 1);
    }
    add_script_handler_t *sh = (add_script_handler_t *) calloc(1, sizeof(*sh));
    if (sh) {
        sh->iface.lpVtbl = &add_script_handler_vtbl;
        sh->ref = 1;
        sh->owner = w;
        HRESULT add_hr = ICoreWebView2_AddScriptToExecuteOnDocumentCreated(
            w->webview, script_wide ? script_wide : L"",
            (ICoreWebView2AddScriptToExecuteOnDocumentCreatedCompletedHandler *) sh);
        add_script_handler_Release(
            (ICoreWebView2AddScriptToExecuteOnDocumentCreatedCompletedHandler *) sh);
        if (FAILED(add_hr)) {
            w->failed = 1;
            set_diag_hr("AddScriptToExecuteOnDocumentCreated failed", add_hr);
        }
    } else {
        w->failed = 1;
        set_diag("out of memory allocating the WebView2 script handler");
    }
    free(script_wide);
    return S_OK;
}

static LRESULT CALLBACK wnd_proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    webview_t *w = (webview_t *) GetWindowLongPtrW(hwnd, GWLP_USERDATA);
    switch (msg) {
    case WM_SIZE:
        if (w) resize_controller(w);
        return 0;
    case WM_CLOSE:
        DestroyWindow(hwnd);
        return 0;
    case WM_DESTROY:
        PostQuitMessage(0);
        return 0;
    case WM_ERASEBKGND:
        return 1;
    default:
        break;
    }
    return DefWindowProcW(hwnd, msg, wp, lp);
}

static int ensure_window_class(void) {
    WNDCLASSEXW wc;
    memset(&wc, 0, sizeof(wc));
    wc.cbSize = sizeof(wc);
    wc.style = CS_HREDRAW | CS_VREDRAW;
    wc.lpfnWndProc = wnd_proc;
    wc.hInstance = GetModuleHandleW(NULL);
    wc.hCursor = LoadCursorW(NULL, (LPCWSTR) IDC_ARROW);
    wc.hbrBackground = (HBRUSH) (COLOR_WINDOW + 1);
    wc.lpszClassName = WINDOW_CLASS;
    if (!RegisterClassExW(&wc)) {
        DWORD err = GetLastError();
        if (err != ERROR_CLASS_ALREADY_EXISTS) {
            char buf[256];
            snprintf(buf, sizeof(buf), "RegisterClassExW failed (GetLastError=%lu)",
                     (unsigned long) err);
            set_diag(buf);
            return 0;
        }
    }
    return 1;
}

static void resolve_user_data(webview_t *w) {
    wchar_t base[512];
    DWORD n = GetEnvironmentVariableW(L"NAXUI_WEBVIEW2_USER_DATA", base, 512);
    if (n == 0 || n >= 512) {
        n = GetEnvironmentVariableW(L"LOCALAPPDATA", base, 512);
        if (n == 0 || n >= 512) {
            GetTempPathW(512, base);
        }
        wcscpy(w->user_data, base);
        wcscat(w->user_data, L"\\NaxUI\\WebView2");
        CreateDirectoryW(base, NULL);
        wchar_t parent[1024];
        wcsncpy(parent, w->user_data, 1023);
        parent[1023] = 0;
        wchar_t *slash = wcsrchr(parent, L'\\');
        if (slash) {
            *slash = 0;
            CreateDirectoryW(parent, NULL);
        }
        CreateDirectoryW(w->user_data, NULL);
    } else {
        wcsncpy(w->user_data, base, 1023);
        w->user_data[1023] = 0;
    }
}

static webview_t *create_webview(int debug, void *parent,
                                 const char *policy) {
    (void) debug;
    (void) parent;
    if (!load_loader()) return NULL;
    if (!ensure_window_class()) return NULL;
    if (!g_com_initialized) {
        HRESULT com_hr = wv_co_initialize_ex(NULL, COINIT_APARTMENTTHREADED);
        if (SUCCEEDED(com_hr)) {
            g_com_initialized = 1;
        } else if (com_hr != RPC_E_CHANGED_MODE) {
            set_diag_hr("CoInitializeEx failed for the WebView2 thread", com_hr);
            return NULL;
        }
    }

    webview_t *w = (webview_t *) calloc(1, sizeof(webview_t));
    if (!w) {
        set_diag("out of memory allocating the WebView2 window");
        return NULL;
    }
    w->bridge = wv_bridge_new();
    if (!w->bridge) {
        set_diag("out of memory allocating the WebView2 bridge");
        free(w);
        return NULL;
    }
    wv_bridge_set_platform(w->bridge, "windows");
    if (policy) {
        char error[WV_BRIDGE_MAX_REASON] = "";
        if (!wv_bridge_configure(w->bridge, policy, error, sizeof(error))) {
            char message[512];
            snprintf(message, sizeof(message),
                     "WebView policy rejected: %s",
                     error[0] ? error : "invalid policy");
            set_diag(message);
            wv_bridge_free(w->bridge);
            free(w);
            return NULL;
        }
    }
    resolve_user_data(w);
    w->hwnd = CreateWindowExW(0, WINDOW_CLASS, L"NaxUI",
                              WS_OVERLAPPEDWINDOW | WS_VISIBLE,
                              CW_USEDEFAULT, CW_USEDEFAULT, 800, 600,
                              NULL, NULL, GetModuleHandleW(NULL), NULL);
    if (!w->hwnd) {
        char buf[256];
        snprintf(buf, sizeof(buf), "CreateWindowExW failed (GetLastError=%lu)",
                 (unsigned long) GetLastError());
        set_diag(buf);
        wv_bridge_free(w->bridge);
        free(w);
        return NULL;
    }
    SetWindowLongPtrW(w->hwnd, GWLP_USERDATA, (LONG_PTR) w);
    ShowWindow(w->hwnd, SW_SHOW);
    UpdateWindow(w->hwnd);

    env_handler_t *eh = (env_handler_t *) calloc(1, sizeof(*eh));
    if (!eh) {
        set_diag("out of memory allocating the WebView2 environment handler");
        DestroyWindow(w->hwnd);
        wv_bridge_free(w->bridge);
        free(w);
        return NULL;
    }
    eh->ref = 1;
    eh->owner = w;
    eh->iface.lpVtbl = &env_handler_vtbl;
    w->env_handler =
        (ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler *) eh;

    HRESULT hr = g_create_env(NULL, w->user_data, NULL,
                              (ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler *) eh);
    if (FAILED(hr)) {
        w->failed = 1;
        set_diag_hr("CreateCoreWebView2EnvironmentWithOptions failed", hr);
    }
    return w;
}

webview_t *webview_create(int debug, void *parent) {
    return create_webview(debug, parent, NULL);
}

webview_t *webview_create_with_policy(int debug, void *parent,
                                      const char *policy) {
    if (!policy) {
        set_diag("WebView policy JSON is required");
        return NULL;
    }
    return create_webview(debug, parent, policy);
}

static ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandlerVtbl
    env_handler_vtbl = {
        env_handler_QueryInterface,
        env_handler_AddRef,
        env_handler_Release,
        env_handler_Invoke,
};

void webview_destroy(webview_t *w) {
    if (!w) return;
    for (int i = 0; i < WV_DOWNLOAD_MAX; i++) {
        if (w->downloads[i].active) unregister_download(NULL,
                                                        &w->downloads[i]);
    }
    if (w->webview && w->nav_token_set) {
        ICoreWebView2_remove_NavigationStarting(w->webview, w->nav_token);
        w->nav_token_set = 0;
    }
    if (w->nav_handler) {
        wv_handler_release(w->nav_handler);
        w->nav_handler = NULL;
    }
    if (w->webview && w->nav_completed_token_set) {
        ICoreWebView2_remove_NavigationCompleted(
            w->webview, w->nav_completed_token);
        w->nav_completed_token_set = 0;
    }
    if (w->nav_completed_handler) {
        wv_handler_release(w->nav_completed_handler);
        w->nav_completed_handler = NULL;
    }
    if (w->webview && w->new_window_token_set) {
        ICoreWebView2_remove_NewWindowRequested(w->webview,
                                                w->new_window_token);
        w->new_window_token_set = 0;
    }
    if (w->new_window_handler) {
        wv_handler_release(w->new_window_handler);
        w->new_window_handler = NULL;
    }
    if (w->webview && w->permission_token_set) {
        ICoreWebView2_remove_PermissionRequested(w->webview,
                                                 w->permission_token);
        w->permission_token_set = 0;
    }
    if (w->permission_handler) {
        wv_handler_release(w->permission_handler);
        w->permission_handler = NULL;
    }
    if (w->webview && w->resource_token_set) {
        ICoreWebView2_remove_WebResourceRequested(w->webview,
                                                  w->resource_token);
        w->resource_token_set = 0;
    }
    if (w->resource_handler) {
        wv_handler_release(w->resource_handler);
        w->resource_handler = NULL;
    }
    if (w->webview && w->download_token_set) {
        ICoreWebView2_4 *webview4 = NULL;
        if (SUCCEEDED(ICoreWebView2_QueryInterface(
                w->webview, &IID_ICoreWebView2_4,
                (void **) &webview4)) &&
            webview4) {
            ICoreWebView2_4_remove_DownloadStarting(webview4,
                                                    w->download_token);
            ICoreWebView2_4_Release(webview4);
        }
        w->download_token_set = 0;
    }
    if (w->download_handler) {
        wv_handler_release(w->download_handler);
        w->download_handler = NULL;
    }
    if (w->message_handler && w->message_token_set && w->webview) {
        ICoreWebView2_remove_WebMessageReceived(w->webview, w->message_token);
        w->message_token_set = 0;
    }
    if (w->message_handler) {
        ICoreWebView2WebMessageReceivedEventHandler_Release(w->message_handler);
        w->message_handler = NULL;
    }
    if (w->controller) {
        ICoreWebView2Controller_Close(w->controller);
        ICoreWebView2Controller_Release(w->controller);
        w->controller = NULL;
    }
    if (w->webview) {
        ICoreWebView2_Release(w->webview);
        w->webview = NULL;
    }
    if (w->environment) {
        ICoreWebView2Environment_Release(w->environment);
        w->environment = NULL;
    }
    if (w->controller_handler) {
        ICoreWebView2CreateCoreWebView2ControllerCompletedHandler_Release(
            w->controller_handler);
        w->controller_handler = NULL;
    }
    if (w->env_handler) {
        ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler_Release(
            w->env_handler);
        w->env_handler = NULL;
    }
    if (w->hwnd) {
        DestroyWindow(w->hwnd);
        w->hwnd = NULL;
    }
    if (w->bridge) {
        wv_bridge_free(w->bridge);
        w->bridge = NULL;
    }
    free(w);
}

void webview_run(webview_t *w) {
    (void) w;
    MSG msg;
    while (GetMessageW(&msg, NULL, 0, 0)) {
        TranslateMessage(&msg);
        DispatchMessageW(&msg);
    }
}

void webview_terminate(webview_t *w) {
    if (!w || !w->hwnd) return;
    PostMessageW(w->hwnd, WM_CLOSE, 0, 0);
}

void webview_set_title(webview_t *w, const char *title) {
    if (!w || !w->hwnd || !title) return;
    wchar_t wide[512];
    utf8_to_wide(title, wide, 512);
    SetWindowTextW(w->hwnd, wide);
}

void webview_set_size(webview_t *w, int width, int height, int hint) {
    (void) hint;
    if (!w || !w->hwnd) return;
    SetWindowPos(w->hwnd, NULL, 0, 0, width, height,
                 SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
    resize_controller(w);
}

void webview_set_html(webview_t *w, const char *html) {
    if (!w || !html) return;
    snprintf(w->pending_html, sizeof(w->pending_html), "%s", html);
    w->has_pending_html = 1;
    w->has_pending_url = 0;
    if (w->ready) apply_pending(w);
}

void webview_navigate(webview_t *w, const char *url) {
    if (!w || !url) return;
    char reason[WV_BRIDGE_MAX_REASON] = "";
    if (!w->bridge || !wv_bridge_configured(w->bridge)) {
        snprintf(reason, sizeof(reason),
                 "navigation policy is not configured");
        wv_bridge_set_last_error(w->bridge, reason);
        emit_navigation_event(w, "navigation.denied", url, reason);
        return;
    }
    if (!wv_bridge_check_url(w->bridge, url, WV_URL_NAVIGATION, reason,
                             sizeof(reason))) {
        wv_bridge_set_last_error(w->bridge, reason);
        emit_navigation_event(w, "navigation.denied", url, reason);
        return;
    }
    if (strlen(url) >= sizeof(w->pending_url)) {
        snprintf(reason, sizeof(reason),
                 "navigation URL exceeds the WebView2 pending buffer");
        wv_bridge_set_last_error(w->bridge, reason);
        emit_navigation_event(w, "navigation.denied", url, reason);
        return;
    }
    snprintf(w->pending_url, sizeof(w->pending_url), "%s", url);
    w->has_pending_url = 1;
    w->has_pending_html = 0;
    if (w->ready) apply_pending(w);
}

void webview_eval(webview_t *w, const char *js) {
    if (!w || !js) return;
    snprintf(w->pending_eval, sizeof(w->pending_eval), "%s", js);
    w->has_pending_eval = 1;
    if (w->ready) apply_pending(w);
}

void webview_pump(webview_t *w) {
    MSG msg;
    int guard = 0;
    while (PeekMessageW(&msg, NULL, 0, 0, PM_REMOVE) && guard < 256) {
        TranslateMessage(&msg);
        DispatchMessageW(&msg);
        guard += 1;
    }
    if (w) {
        apply_pending(w);
        process_native_requests(w);
        flush_typed_outbound(w);
    }
}

const char *webview_poll_message(webview_t *w) {
    if (!w || w->msg_head == w->msg_tail) return NULL;
    char *out = w->messages[w->msg_head];
    w->msg_head = (w->msg_head + 1) % WV_MSG_QUEUE;
    return out;
}

int webview_configure_policy(webview_t *w, const char *policy) {
    if (!w || !w->bridge || !policy) return 0;
    wv_bridge *candidate = wv_bridge_new();
    if (!candidate) {
        set_diag("could not allocate the WebView policy candidate");
        return 0;
    }
    wv_bridge_set_platform(candidate, "windows");
    char error[WV_BRIDGE_MAX_REASON] = "";
    if (!wv_bridge_configure(candidate, policy, error, sizeof(error))) {
        char message[512];
        snprintf(message, sizeof(message),
                 "WebView policy rejected: %s",
                 error[0] ? error : "invalid policy");
        set_diag(message);
        wv_bridge_free(candidate);
        return 0;
    }
    wv_bridge_free(candidate);

    remove_protocol_filters(w);
    if (!wv_bridge_configure(w->bridge, policy, error, sizeof(error))) {
        add_protocol_filters(w);
        char message[512];
        snprintf(message, sizeof(message),
                 "WebView policy rejected: %s",
                 error[0] ? error : "invalid policy");
        set_diag(message);
        return 0;
    }
    add_protocol_filters(w);
    return 1;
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

int webview_emit(webview_t *w, const char *event,
                 const char *payload_json) {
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
    if (!w || !w->bridge || !paths_json) return 0;
    int ok = wv_bridge_deliver_drop_paths(w->bridge, paths_json) ? 1 : 0;
    flush_typed_outbound(w);
    return ok;
}

void webview_post(webview_t *w, const char *text) {
    if (!w || !w->webview || !text) return;
    wchar_t wide[WV_MSG_MAX];
    utf8_to_wide(text, wide, WV_MSG_MAX);
    ICoreWebView2_PostWebMessageAsString(w->webview, wide);
}

int webview_ready(webview_t *w) {
    if (!w) return 0;
    return w->ready && w->webview ? 1 : 0;
}

const char *webview_last_eval(webview_t *w) {
    if (!w) return "";
    return w->last_eval;
}

int webview_window_visible(webview_t *w) {
    if (!w || !w->hwnd) return 0;
    return IsWindowVisible(w->hwnd) ? 1 : 0;
}
