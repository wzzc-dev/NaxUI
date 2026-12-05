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
#include "WebView2.h"

#define WV_MSG_MAX 4096
#define WV_MSG_QUEUE 32

typedef HRESULT (STDAPICALLTYPE *create_env_fn)(
    PCWSTR browser_executable_folder,
    PCWSTR user_data_folder,
    ICoreWebView2EnvironmentOptions *options,
    ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler *handler);
typedef HRESULT (STDAPICALLTYPE *browser_version_fn)(PCWSTR browser_executable_folder,
                                                     LPWSTR *version_info);

typedef struct webview_s {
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
} webview_t;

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
} add_script_handler_t;

typedef struct exec_handler_s {
    ICoreWebView2ExecuteScriptCompletedHandler iface;
    LONG ref;
    webview_t *owner;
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
    int next = w->msg_tail;
    wide_to_utf8(wide, w->messages[next], WV_MSG_MAX);
    wv_co_task_mem_free(wide);
    w->msg_tail = (next + 1) % WV_MSG_QUEUE;
    if (w->msg_tail == w->msg_head) {
        w->msg_head = (w->msg_head + 1) % WV_MSG_QUEUE;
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
    (void) This;
    (void) error_code;
    (void) script_id;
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
    if (h->owner && SUCCEEDED(error_code) && result_object_as_json) {
        wide_to_utf8(result_object_as_json, h->owner->last_eval,
                     sizeof(h->owner->last_eval));
    }
    return S_OK;
}

static ICoreWebView2ExecuteScriptCompletedHandlerVtbl exec_handler_vtbl = {
    exec_handler_QueryInterface,
    exec_handler_AddRef,
    exec_handler_Release,
    exec_handler_Invoke,
};

static const wchar_t *INJECT_JS =
    L"window.naxui = window.naxui || {};"
    L"window.naxui.post = function(s){window.chrome.webview.postMessage(String(s));};"
    L"window.naxui.receive = window.naxui.receive || function(s){"
    L"  window.dispatchEvent(new CustomEvent('naxui-message',{detail:String(s)}));"
    L"};"
    L"window.chrome.webview.addEventListener('message',function(e){"
    L"  if(window.naxui.receive){window.naxui.receive(String(e.data));}"
    L"});";

static void resize_controller(webview_t *w) {
    if (!w || !w->controller || !w->hwnd) return;
    RECT rc;
    GetClientRect(w->hwnd, &rc);
    ICoreWebView2Controller_put_Bounds(w->controller, rc);
}

static void apply_pending(webview_t *w) {
    if (!w || !w->ready || !w->webview) return;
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
            ICoreWebView2_NavigateToString(w->webview, wide);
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

    ICoreWebView2Controller_put_IsVisible(result, TRUE);
    resize_controller(w);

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

    add_script_handler_t *sh = (add_script_handler_t *) calloc(1, sizeof(*sh));
    if (sh) {
        sh->iface.lpVtbl = &add_script_handler_vtbl;
        sh->ref = 1;
        HRESULT add_hr = ICoreWebView2_AddScriptToExecuteOnDocumentCreated(
            w->webview, INJECT_JS,
            (ICoreWebView2AddScriptToExecuteOnDocumentCreatedCompletedHandler *) sh);
        add_script_handler_Release(
            (ICoreWebView2AddScriptToExecuteOnDocumentCreatedCompletedHandler *) sh);
        if (FAILED(add_hr)) {
            // Older runtimes still support ExecuteScript; the page bridge is
            // best-effort here and the smoke reports the real failure.
            set_diag_hr("AddScriptToExecuteOnDocumentCreated failed", add_hr);
        }
    }

    w->ready = 1;
    apply_pending(w);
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

webview_t *webview_create(int debug, void *parent) {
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

static ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandlerVtbl
    env_handler_vtbl = {
        env_handler_QueryInterface,
        env_handler_AddRef,
        env_handler_Release,
        env_handler_Invoke,
};

void webview_destroy(webview_t *w) {
    if (!w) return;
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
    (void) w;
    MSG msg;
    int guard = 0;
    while (PeekMessageW(&msg, NULL, 0, 0, PM_REMOVE) && guard < 256) {
        TranslateMessage(&msg);
        DispatchMessageW(&msg);
        guard += 1;
    }
}

const char *webview_poll_message(webview_t *w) {
    if (!w || w->msg_head == w->msg_tail) return NULL;
    char *out = w->messages[w->msg_head];
    w->msg_head = (w->msg_head + 1) % WV_MSG_QUEUE;
    return out;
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
