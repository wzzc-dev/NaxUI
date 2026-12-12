// Native Windows backend for NaxUI.
//
// This is a real Win32 window backend, not a descriptor: it registers a window
// class, owns a genuine message loop, paints the shared Nax node tree into a
// 32-bit top-down DIB, uploads that frame to D3D11, and presents it through a
// DXGI flip-model swap chain.  GDI/DIB BitBlt remains the fallback.  The shared
// Nax node tree is still painted by core/paint.n; this file only implements the
// nu_* primitive boundary.
//
// Rendering path: DirectWrite/D2D color-glyph text when available, with GDI
// text as a fail-safe fallback, plus software alpha-blended rectangles/lines
// into a DIB section, a full-frame BGRA texture upload, and a full-screen GPU
// pass. Primitive rasterization and exact local clip tests share the same
// fixed-point CTM as core hit testing. No WSL or cross-compiled Linux binary is
// used here.

#define _CRT_SECURE_NO_WARNINGS
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <commdlg.h>
#include <commctrl.h>
#include <d3d11.h>
#include <d3dcompiler.h>
#include <dxgi.h>
#include <dxgi1_2.h>
#include <limits.h>
#include <math.h>
#include <oleacc.h>
#include <oleauto.h>
#include <shellapi.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "image.h"
#include "platform.h"
#include "transform.h"
#include "windows_text.h"

#define NU_EVENT_MAX_TEXT 1024
#define NU_EVENT_QUEUE 64
#define NU_MAX_WINDOWS 16
#define NU_CLIP_MAX 32
#define NU_CTM_MAX 32
#define NU_TEXT_MASK_PAD 8
#define NU_FONT_CACHE 64
#define NAXUI_TEST_HOOK_PREEDIT 0x4e415850
#define NAXUI_TEST_HOOK_COMMIT 0x4e415843
#define NU_WM_RANGE_VALUE (WM_APP + 1)
#define NU_WM_SELECT (WM_APP + 2)
#define NU_DESKTOP_MENU_DEPTH_MAX 12
#define NU_DESKTOP_PATH_MAX 4096
#define NU_DESKTOP_HOTKEY_MAX 16
#define NU_DESKTOP_ACCEL_MAX 64
#define NU_DESKTOP_CMD_BASE 10000
#define NU_DESKTOP_CMD_APP_ABOUT 50000
#define NU_DESKTOP_CMD_APP_QUIT 50001
#define NU_DESKTOP_CMD_EDIT_CUT 50010
#define NU_DESKTOP_CMD_EDIT_COPY 50011
#define NU_DESKTOP_CMD_EDIT_PASTE 50012
#define NU_DESKTOP_CMD_EDIT_SELECT_ALL 50013
#define NU_DESKTOP_CMD_TRAY_SHOW 50020
#define NU_DESKTOP_CMD_TRAY_HIDE 50021
#define NU_DESKTOP_CMD_TRAY_QUIT 50022

#define NU_WM_TRAY_CALLBACK (WM_APP + 3)
#define NU_TRAY_ICON_ID 1

#define NU_STATE_UNAVAILABLE 0x00000001
#define NU_STATE_SELECTED 0x00000002
#define NU_STATE_FOCUSED 0x00000004
#define NU_STATE_CHECKED 0x00000010
#define NU_STATE_EXPANDED 0x00000400
#define NU_STATE_COLLAPSED 0x00000800
#define NU_STATE_FOCUSABLE 0x00100000

static const GUID NU_IID_ID3D11Texture2D =
    {0x6f15aaf2, 0xd208, 0x4e89, {0x9a, 0xb4, 0x48, 0x95, 0x35, 0xd3, 0x4f, 0x9c}};

#ifndef GET_X_LPARAM
#define GET_X_LPARAM(lp) ((int) (short) LOWORD(lp))
#define GET_Y_LPARAM(lp) ((int) (short) HIWORD(lp))
#endif

// Nax's linker can pull in crtbegin-like objects on some hosts; keep the
// portable symbol available for those archives.
void *__dso_handle = 0;

typedef struct {
    HDC dc;
    HBITMAP bitmap;
    HGDIOBJ previous;
    void *bits;
    int width;
    int height;
} nu_dib_t;

typedef struct {
    int code;
    int window_id;
    int x;
    int y;
    int key;
    int scroll;
    int scroll_x;
    int width;
    int height;
    int shift;
    int ctrl;
    int alt;
    int meta;
    int repeat;
    char text[NU_EVENT_MAX_TEXT];
} nu_event_t;

typedef struct {
    int size;
    int bold;
    int italic;
    int wide;
    HFONT font;
} nu_font_t;

typedef struct {
    IDXGISwapChain *swap;
    ID3D11Device *device;
    ID3D11DeviceContext *context;
    ID3D11VertexShader *vertex_shader;
    ID3D11PixelShader *pixel_shader;
    ID3D11Texture2D *frame_texture;
    ID3D11ShaderResourceView *frame_view;
    ID3D11SamplerState *sampler;
    ID3D11RasterizerState *rasterizer;
    ID3D11RenderTargetView *target;
    int width;
    int height;
    int hardware;
    int flip;
    int occluded;
    int ready;
} nu_d3d_t;

typedef struct {
    int id;
    int used;
    HWND hwnd;
    int width;
    int height;
    nu_dib_t back;
    nu_d3d_t d3d;
    int backend_d3d;
    int force_backend; // 0 = auto, 1 = require D3D11, 2 = force GDI
    int backend_fail_closed;
    int destroying;
    int mouse_tracking;
    int borderless;
    int fullscreen;
    int fullscreen_restore_valid;
    WINDOWPLACEMENT fullscreen_restore;
    wchar_t base_title[512];
    char title[512];
} nu_win32_window_t;

typedef struct nu_a11y_node {
    char *path;
    char *role;
    char *label;
    char *hint;
    char *value;
    int checked;
    int expanded;
    int selected;
    int range_value;
    int min;
    int max;
    int x;
    int y;
    int w;
    int h;
    int actionable;
    int enabled;
    int child_count;
    struct nu_a11y_node *children;
} nu_a11y_node_t;

typedef struct nu_acc {
    IAccessible acc;
    LONG refs;
    int is_root;
    int owns_node;
    nu_a11y_node_t *node;
    struct nu_acc *parent;
} nu_acc_t;

static int g_snapshot;
static nu_dib_t g_snap;
static int g_test_hooks;

static nu_win32_window_t g_windows[NU_MAX_WINDOWS];
static nu_win32_window_t g_empty_window;
static int g_active_window = -1;
static int g_focus_window = -1;

static nu_win32_window_t *nui_active_window(void) {
    if (g_active_window < 0 || g_active_window >= NU_MAX_WINDOWS) {
        return &g_empty_window;
    }
    return &g_windows[g_active_window];
}

static nu_win32_window_t *nui_window_for_hwnd(HWND hwnd) {
    int i;
    if (!hwnd) return NULL;
    for (i = 0; i < NU_MAX_WINDOWS; i++) {
        if (g_windows[i].used && g_windows[i].hwnd == hwnd) {
            return &g_windows[i];
        }
    }
    return NULL;
}

static HWND nui_focus_hwnd(void) {
    if (g_focus_window >= 0 && g_focus_window < NU_MAX_WINDOWS &&
        g_windows[g_focus_window].used && g_windows[g_focus_window].hwnd) {
        return g_windows[g_focus_window].hwnd;
    }
    if (g_active_window >= 0 && g_active_window < NU_MAX_WINDOWS &&
        g_windows[g_active_window].used && g_windows[g_active_window].hwnd) {
        return g_windows[g_active_window].hwnd;
    }
    return NULL;
}

static int nui_focus_window_id(void) {
    if (g_focus_window >= 0 && g_focus_window < NU_MAX_WINDOWS &&
        g_windows[g_focus_window].used && g_windows[g_focus_window].hwnd) {
        return g_focus_window;
    }
    if (g_active_window >= 0 && g_active_window < NU_MAX_WINDOWS &&
        g_windows[g_active_window].used && g_windows[g_active_window].hwnd) {
        return g_active_window;
    }
    for (int i = 0; i < NU_MAX_WINDOWS; i++) {
        if (g_windows[i].used && g_windows[i].hwnd) return i;
    }
    return -1;
}

#define g_hwnd (nui_active_window()->hwnd)
#define g_win_w (nui_active_window()->width)
#define g_win_h (nui_active_window()->height)
#define g_back (nui_active_window()->back)
#define g_d3d (nui_active_window()->d3d)
#define g_backend_d3d (nui_active_window()->backend_d3d)
#define g_force_backend (nui_active_window()->force_backend)
#define g_backend_fail_closed (nui_active_window()->backend_fail_closed)
#define g_base_title (nui_active_window()->base_title)

void nu_close(void);

static nu_event_t g_queue[NU_EVENT_QUEUE];
static int g_queue_head;
static int g_queue_tail;
static int g_queue_count;
static nu_event_t g_current;
static int g_key_tokens[NU_MAX_WINDOWS][256];

static HMENU g_desktop_menu_bar;
static HMENU g_desktop_context_menu;
static HACCEL g_desktop_accel;
static ACCEL g_desktop_accels[NU_DESKTOP_ACCEL_MAX];
static int g_desktop_accel_count;
static char g_desktop_last_path[NU_DESKTOP_PATH_MAX];
static int g_desktop_message_result = -1;
static char g_desktop_dialog_blocker[512];

typedef struct {
    int token;
    int used;
} nu_desktop_hotkey_t;

static nu_desktop_hotkey_t g_desktop_hotkeys[NU_DESKTOP_HOTKEY_MAX];

static HWND g_tray_hwnd;
static HMENU g_tray_menu;
static int g_tray_icon_added;
static int g_tray_class_registered;
static char g_tray_blocker[512];

typedef struct {
    naxui_affine_t transform;
    double x;
    double y;
    double w;
    double h;
} nu_clip_t;

static nu_clip_t g_clip[NU_CLIP_MAX];
static int g_clip_depth;
static int g_clip_overflow;
static naxui_affine_t g_ctm[NU_CTM_MAX];
static int g_ctm_depth;
static int g_ctm_overflow;
static nu_dib_t g_text_scratch;
static long g_diag_blend_writes;

static nu_font_t g_fonts[NU_FONT_CACHE];
static int g_font_count;
static HDC g_metrics_dc;
static HBITMAP g_metrics_bitmap;
static HGDIOBJ g_metrics_previous;

static char g_a11y_json[32768];
static nu_a11y_node_t g_a11y_tree;
static int g_a11y_tree_valid;
static nu_a11y_node_t g_a11y_prev_tree;
static int g_a11y_prev_valid;
static char g_a11y_sel_path[256];
static int g_a11y_sel_anchor;
static int g_a11y_sel_caret;
static int g_a11y_sel_active;
static nu_acc_t g_root_acc;
static int g_preedit_active;
static char g_preedit_text[512];
static int g_preedit_caret;
static int g_ime_spot_x;
static int g_ime_spot_y;
static int g_ime_spot_valid;
static int g_suppress_wm_chars;
static DWORD g_suppress_wm_chars_deadline;

static wchar_t g_pending_high_surrogate;
static int g_has_pending_high_surrogate;

static HMODULE g_imm32;
static int g_imm32_loaded;
static HIMC (WINAPI *g_imm_get_context)(HWND);
static BOOL (WINAPI *g_imm_release_context)(HWND, HIMC);
static LONG (WINAPI *g_imm_get_composition_string)(HIMC, DWORD, LPVOID, DWORD);
static BOOL (WINAPI *g_imm_set_candidate_window)(HIMC, LPCANDIDATEFORM);
static BOOL (WINAPI *g_imm_set_composition_window)(HIMC, LPCOMPOSITIONFORM);

static HMODULE g_oleacc;
static HMODULE g_oleaut32;
static int g_acc_modules_loaded;
static LRESULT (WINAPI *g_lresult_from_object)(REFIID, WPARAM, IUnknown *);
static BSTR (WINAPI *g_sys_alloc_string)(const OLECHAR *);

// UI Automation is loaded dynamically so the MinGW/Zig link line does not
// gain UIAutomationCore.lib. The provider below is a hand-written COM vtable.
#define NU_UIA_ROOT_OBJECT_ID (-25)
#define NU_UIA_APPEND_RUNTIME_ID 3
#define NU_UIA_STRUCTURE_CHILDREN_INVALIDATED 2

#define NU_UIA_PATTERN_INVOKE 10000
#define NU_UIA_PATTERN_VALUE 10002
#define NU_UIA_PATTERN_RANGE_VALUE 10003
#define NU_UIA_PATTERN_TEXT 10014
#define NU_UIA_PATTERN_TOGGLE 10015

#define NU_UIA_PROP_CONTROL_TYPE 30003
#define NU_UIA_PROP_NAME 30005
#define NU_UIA_PROP_HAS_KEYBOARD_FOCUS 30008
#define NU_UIA_PROP_IS_KEYBOARD_FOCUSABLE 30009
#define NU_UIA_PROP_IS_ENABLED 30010
#define NU_UIA_PROP_AUTOMATION_ID 30011
#define NU_UIA_PROP_CLASS_NAME 30012
#define NU_UIA_PROP_HELP_TEXT 30013
#define NU_UIA_PROP_IS_CONTROL_ELEMENT 30016
#define NU_UIA_PROP_IS_CONTENT_ELEMENT 30017
#define NU_UIA_PROP_NATIVE_WINDOW_HANDLE 30020
#define NU_UIA_PROP_IS_OFFSCREEN 30022
#define NU_UIA_PROP_FRAMEWORK_ID 30024
#define NU_UIA_PROP_PROCESS_ID 30002
#define NU_UIA_PROP_VALUE_VALUE 30045
#define NU_UIA_PROP_VALUE_IS_READ_ONLY 30046
#define NU_UIA_PROP_IS_RANGE_VALUE_AVAILABLE 30033
#define NU_UIA_PROP_IS_TEXT_AVAILABLE 30040
#define NU_UIA_PROP_IS_TOGGLE_AVAILABLE 30041
#define NU_UIA_PROP_IS_VALUE_AVAILABLE 30043
#define NU_UIA_PROP_RANGE_VALUE_VALUE 30047
#define NU_UIA_PROP_RANGE_VALUE_IS_READ_ONLY 30048
#define NU_UIA_PROP_RANGE_VALUE_MINIMUM 30049
#define NU_UIA_PROP_RANGE_VALUE_MAXIMUM 30050
#define NU_UIA_PROP_RANGE_VALUE_LARGE_CHANGE 30051
#define NU_UIA_PROP_RANGE_VALUE_SMALL_CHANGE 30052
#define NU_UIA_PROP_TOGGLE_STATE 30086

#define NU_UIA_EVENT_INVOKE_INVOKED 20009
#define NU_UIA_EVENT_TEXT_SELECTION_CHANGED 20014
#define NU_UIA_EVENT_TEXT_CHANGED 20015
#define NU_UIA_EVENT_FOCUS_CHANGED 20005

#define NU_UIA_TEXT_ENDPOINT_START 0
#define NU_UIA_TEXT_ENDPOINT_END 1
#define NU_UIA_TEXT_UNIT_CHARACTER 0
#define NU_UIA_TEXT_UNIT_WORD 2
#define NU_UIA_TEXT_UNIT_LINE 3
#define NU_UIA_TEXT_UNIT_PARAGRAPH 4
#define NU_UIA_TEXT_UNIT_DOCUMENT 6
#define NU_UIA_TEXT_SELECTION_SINGLE 1

#define NU_UIA_CT_BUTTON 50000
#define NU_UIA_CT_CHECKBOX 50002
#define NU_UIA_CT_COMBOBOX 50003
#define NU_UIA_CT_EDIT 50004
#define NU_UIA_CT_PROGRESSBAR 50012
#define NU_UIA_CT_RADIOBUTTON 50013
#define NU_UIA_CT_SLIDER 50016
#define NU_UIA_CT_TEXT 50020
#define NU_UIA_CT_TREE 50024
#define NU_UIA_CT_TREEITEM 50025
#define NU_UIA_CT_GROUP 50026
#define NU_UIA_CT_DATAGRID 50028
#define NU_UIA_CT_WINDOW 50032
#define NU_UIA_CT_SEPARATOR 50038

typedef struct nu_uia_rect {
    double left;
    double top;
    double width;
    double height;
} nu_uia_rect_t;

typedef struct nu_uia_simple_vtbl {
    HRESULT (STDMETHODCALLTYPE *QueryInterface)(void *, REFIID, void **);
    ULONG (STDMETHODCALLTYPE *AddRef)(void *);
    ULONG (STDMETHODCALLTYPE *Release)(void *);
    HRESULT (STDMETHODCALLTYPE *get_ProviderOptions)(void *, int *);
    HRESULT (STDMETHODCALLTYPE *GetPatternProvider)(void *, int, void **);
    HRESULT (STDMETHODCALLTYPE *GetPropertyValue)(void *, int, VARIANT *);
    HRESULT (STDMETHODCALLTYPE *get_HostRawElementProvider)(void *, void **);
} nu_uia_simple_vtbl_t;

typedef struct nu_uia_simple {
    nu_uia_simple_vtbl_t *lpVtbl;
} nu_uia_simple_t;

typedef struct nu_uia_fragment_vtbl {
    HRESULT (STDMETHODCALLTYPE *QueryInterface)(void *, REFIID, void **);
    ULONG (STDMETHODCALLTYPE *AddRef)(void *);
    ULONG (STDMETHODCALLTYPE *Release)(void *);
    HRESULT (STDMETHODCALLTYPE *Navigate)(void *, int, void **);
    HRESULT (STDMETHODCALLTYPE *GetRuntimeId)(void *, SAFEARRAY **);
    HRESULT (STDMETHODCALLTYPE *get_BoundingRectangle)(void *, nu_uia_rect_t *);
    HRESULT (STDMETHODCALLTYPE *GetEmbeddedFragmentRoots)(void *, SAFEARRAY **);
    HRESULT (STDMETHODCALLTYPE *SetFocus)(void *);
    HRESULT (STDMETHODCALLTYPE *get_FragmentRoot)(void *, void **);
} nu_uia_fragment_vtbl_t;

typedef struct nu_uia_fragment {
    nu_uia_fragment_vtbl_t *lpVtbl;
} nu_uia_fragment_t;

typedef struct nu_uia_fragment_root_vtbl {
    HRESULT (STDMETHODCALLTYPE *QueryInterface)(void *, REFIID, void **);
    ULONG (STDMETHODCALLTYPE *AddRef)(void *);
    ULONG (STDMETHODCALLTYPE *Release)(void *);
    HRESULT (STDMETHODCALLTYPE *ElementProviderFromPoint)(void *, double, double, void **);
    HRESULT (STDMETHODCALLTYPE *GetFocus)(void *, void **);
} nu_uia_fragment_root_vtbl_t;

typedef struct nu_uia_fragment_root {
    nu_uia_fragment_root_vtbl_t *lpVtbl;
} nu_uia_fragment_root_t;

typedef struct nu_uia_invoke_vtbl {
    HRESULT (STDMETHODCALLTYPE *QueryInterface)(void *, REFIID, void **);
    ULONG (STDMETHODCALLTYPE *AddRef)(void *);
    ULONG (STDMETHODCALLTYPE *Release)(void *);
    HRESULT (STDMETHODCALLTYPE *Invoke)(void *);
} nu_uia_invoke_vtbl_t;

typedef struct nu_uia_invoke {
    nu_uia_invoke_vtbl_t *lpVtbl;
} nu_uia_invoke_t;

typedef struct nu_uia_value_vtbl {
    HRESULT (STDMETHODCALLTYPE *QueryInterface)(void *, REFIID, void **);
    ULONG (STDMETHODCALLTYPE *AddRef)(void *);
    ULONG (STDMETHODCALLTYPE *Release)(void *);
    HRESULT (STDMETHODCALLTYPE *SetValue)(void *, LPCWSTR);
    HRESULT (STDMETHODCALLTYPE *get_Value)(void *, BSTR *);
    HRESULT (STDMETHODCALLTYPE *get_IsReadOnly)(void *, BOOL *);
} nu_uia_value_vtbl_t;

typedef struct nu_uia_value {
    nu_uia_value_vtbl_t *lpVtbl;
} nu_uia_value_t;

typedef struct nu_uia_toggle_vtbl {
    HRESULT (STDMETHODCALLTYPE *QueryInterface)(void *, REFIID, void **);
    ULONG (STDMETHODCALLTYPE *AddRef)(void *);
    ULONG (STDMETHODCALLTYPE *Release)(void *);
    HRESULT (STDMETHODCALLTYPE *Toggle)(void *);
    HRESULT (STDMETHODCALLTYPE *get_ToggleState)(void *, int *);
} nu_uia_toggle_vtbl_t;

typedef struct nu_uia_toggle {
    nu_uia_toggle_vtbl_t *lpVtbl;
} nu_uia_toggle_t;

typedef struct nu_uia_range_value_vtbl {
    HRESULT (STDMETHODCALLTYPE *QueryInterface)(void *, REFIID, void **);
    ULONG (STDMETHODCALLTYPE *AddRef)(void *);
    ULONG (STDMETHODCALLTYPE *Release)(void *);
    HRESULT (STDMETHODCALLTYPE *SetValue)(void *, double);
    HRESULT (STDMETHODCALLTYPE *get_Value)(void *, double *);
    HRESULT (STDMETHODCALLTYPE *get_IsReadOnly)(void *, BOOL *);
    HRESULT (STDMETHODCALLTYPE *get_Maximum)(void *, double *);
    HRESULT (STDMETHODCALLTYPE *get_Minimum)(void *, double *);
    HRESULT (STDMETHODCALLTYPE *get_LargeChange)(void *, double *);
    HRESULT (STDMETHODCALLTYPE *get_SmallChange)(void *, double *);
} nu_uia_range_value_vtbl_t;

typedef struct nu_uia_range_value {
    nu_uia_range_value_vtbl_t *lpVtbl;
} nu_uia_range_value_t;

typedef struct nu_uia_point {
    double x;
    double y;
} nu_uia_point_t;

typedef struct nu_uia_text_vtbl {
    HRESULT (STDMETHODCALLTYPE *QueryInterface)(void *, REFIID, void **);
    ULONG (STDMETHODCALLTYPE *AddRef)(void *);
    ULONG (STDMETHODCALLTYPE *Release)(void *);
    HRESULT (STDMETHODCALLTYPE *GetSelection)(void *, SAFEARRAY **);
    HRESULT (STDMETHODCALLTYPE *GetVisibleRanges)(void *, SAFEARRAY **);
    HRESULT (STDMETHODCALLTYPE *RangeFromChild)(void *, void *, void **);
    HRESULT (STDMETHODCALLTYPE *RangeFromPoint)(void *, nu_uia_point_t, void **);
    HRESULT (STDMETHODCALLTYPE *get_DocumentRange)(void *, void **);
    HRESULT (STDMETHODCALLTYPE *get_SupportedTextSelection)(void *, int *);
} nu_uia_text_vtbl_t;

typedef struct nu_uia_text {
    nu_uia_text_vtbl_t *lpVtbl;
} nu_uia_text_t;

typedef struct nu_uia_text_range_vtbl {
    HRESULT (STDMETHODCALLTYPE *QueryInterface)(void *, REFIID, void **);
    ULONG (STDMETHODCALLTYPE *AddRef)(void *);
    ULONG (STDMETHODCALLTYPE *Release)(void *);
    HRESULT (STDMETHODCALLTYPE *Clone)(void *, void **);
    HRESULT (STDMETHODCALLTYPE *Compare)(void *, void *, BOOL *);
    HRESULT (STDMETHODCALLTYPE *CompareEndpoints)(void *, int, void *, int, int *);
    HRESULT (STDMETHODCALLTYPE *ExpandToEnclosingUnit)(void *, int);
    HRESULT (STDMETHODCALLTYPE *FindAttribute)(void *, int, VARIANT, BOOL, void **);
    HRESULT (STDMETHODCALLTYPE *FindText)(void *, BSTR, BOOL, BOOL, void **);
    HRESULT (STDMETHODCALLTYPE *GetAttributeValue)(void *, int, VARIANT *);
    HRESULT (STDMETHODCALLTYPE *GetBoundingRectangles)(void *, SAFEARRAY **);
    HRESULT (STDMETHODCALLTYPE *GetEnclosingElement)(void *, void **);
    HRESULT (STDMETHODCALLTYPE *GetText)(void *, int, BSTR *);
    HRESULT (STDMETHODCALLTYPE *Move)(void *, int, int, int *);
    HRESULT (STDMETHODCALLTYPE *MoveEndpointByUnit)(void *, int, int, int, int *);
    HRESULT (STDMETHODCALLTYPE *MoveEndpointByRange)(void *, int, void *, int);
    HRESULT (STDMETHODCALLTYPE *Select)(void *);
    HRESULT (STDMETHODCALLTYPE *AddToSelection)(void *);
    HRESULT (STDMETHODCALLTYPE *RemoveFromSelection)(void *);
    HRESULT (STDMETHODCALLTYPE *ScrollIntoView)(void *, BOOL);
    HRESULT (STDMETHODCALLTYPE *GetChildren)(void *, SAFEARRAY **);
} nu_uia_text_range_vtbl_t;

typedef struct nu_uia_text_range {
    nu_uia_text_range_vtbl_t *lpVtbl;
    LONG refs;
    char *path;
    int start;
    int end;
} nu_uia_text_range_t;

typedef struct nu_uia {
    nu_uia_simple_t simple;
    nu_uia_fragment_t fragment;
    nu_uia_fragment_root_t fragment_root;
    nu_uia_invoke_t invoke;
    nu_uia_value_t value;
    nu_uia_toggle_t toggle;
    nu_uia_range_value_t range_value;
    nu_uia_text_t text;
    LONG refs;
    int is_root;
    char *path;
    char *parent_path;
    int index;
} nu_uia_t;

static HMODULE g_uia_core;
static int g_uia_loaded;
static LRESULT (WINAPI *g_uia_return_raw_element_provider)(HWND, WPARAM, LPARAM, void *);
static HRESULT (WINAPI *g_uia_host_provider_from_hwnd)(HWND, void **);
static HRESULT (WINAPI *g_uia_raise_structure_changed)(void *, int, int *, int);
static HRESULT (WINAPI *g_uia_raise_automation_event)(void *, int);
static HRESULT (WINAPI *g_uia_raise_property_changed)(void *, int, VARIANT, VARIANT);
static SAFEARRAY *(WINAPI *g_safe_array_create_vector)(VARTYPE, LONG, ULONG);
static HRESULT (WINAPI *g_safe_array_put_element)(SAFEARRAY *, LONG *, void *);
static HRESULT (WINAPI *g_safe_array_access_data)(SAFEARRAY *, void **);
static HRESULT (WINAPI *g_safe_array_unaccess_data)(SAFEARRAY *);
static void (WINAPI *g_sys_free_string)(BSTR);
static nu_uia_t g_root_uia;
static int g_uia_root_initialized;
static SRWLOCK g_a11y_lock = SRWLOCK_INIT;

static int rect_width(const RECT *r) {
    return (int) (r->right - r->left);
}

static int rect_height(const RECT *r) {
    return (int) (r->bottom - r->top);
}

static void dib_free(nu_dib_t *dib) {
    if (dib->dc) {
        if (dib->previous) SelectObject(dib->dc, dib->previous);
        DeleteDC(dib->dc);
    }
    if (dib->bitmap) DeleteObject(dib->bitmap);
    memset(dib, 0, sizeof(*dib));
}

static int dib_resize(nu_dib_t *dib, int width, int height) {
    if (width < 1 || height < 1) {
        dib_free(dib);
        return 0;
    }
    if (dib->dc && dib->width == width && dib->height == height) return 1;

    dib_free(dib);
    dib->dc = CreateCompatibleDC(NULL);
    if (!dib->dc) return 0;

    BITMAPINFO info;
    memset(&info, 0, sizeof(info));
    info.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
    info.bmiHeader.biWidth = width;
    info.bmiHeader.biHeight = -height; // top-down
    info.bmiHeader.biPlanes = 1;
    info.bmiHeader.biBitCount = 32;
    info.bmiHeader.biCompression = BI_RGB;

    dib->bitmap = CreateDIBSection(dib->dc, &info, DIB_RGB_COLORS,
                                   &dib->bits, NULL, 0);
    if (!dib->bitmap || !dib->bits) {
        dib_free(dib);
        return 0;
    }
    dib->previous = SelectObject(dib->dc, dib->bitmap);
    dib->width = width;
    dib->height = height;
    memset(dib->bits, 0, (size_t) width * (size_t) height * 4U);
    return 1;
}

static nu_dib_t *active_dib(void) {
    if (g_snapshot) return &g_snap;
    return &g_back;
}

int nu_diag_enabled(void) {
    static int cached = -1;
    if (cached < 0) {
        const char *value = getenv("NAXUI_SNAPSHOT_DIAGNOSTICS");
        cached = value && strcmp(value, "1") == 0;
    }
    return cached;
}

static int diag_nonpaper_pixels(const nu_dib_t *dib, int *out_min_x,
                                int *out_min_y, int *out_max_x,
                                int *out_max_y) {
    int count = 0;
    int min_x = -1;
    int min_y = -1;
    int max_x = -1;
    int max_y = -1;
    if (!dib || !dib->bits) return 0;
    for (int y = 0; y < dib->height; y++) {
        const uint8_t *row = (const uint8_t *) dib->bits +
                             (size_t) y * (size_t) dib->width * 4U;
        for (int x = 0; x < dib->width; x++) {
            const uint8_t *pixel = row + (size_t) x * 4U;
            if (pixel[0] == 27 && pixel[1] == 27 && pixel[2] == 27) continue;
            if (min_x < 0 || x < min_x) min_x = x;
            if (min_y < 0 || y < min_y) min_y = y;
            if (x > max_x) max_x = x;
            if (y > max_y) max_y = y;
            count++;
        }
    }
    if (out_min_x) *out_min_x = min_x;
    if (out_min_y) *out_min_y = min_y;
    if (out_max_x) *out_max_x = max_x;
    if (out_max_y) *out_max_y = max_y;
    return count;
}

int nu_diag_is_snapshot_dc(HDC dc) {
    return g_snapshot && g_snap.dc == dc;
}

int nu_diag_snapshot_nonpaper(void) {
    return diag_nonpaper_pixels(&g_snap, NULL, NULL, NULL, NULL);
}

int nu_diag_snapshot_pixel(int x, int y) {
    const uint8_t *pixel;
    if (!g_snap.bits || x < 0 || y < 0 ||
        x >= g_snap.width || y >= g_snap.height) {
        return -1;
    }
    pixel = (const uint8_t *) g_snap.bits +
            (size_t) y * (size_t) g_snap.width * 4U + (size_t) x * 4U;
    return ((int) pixel[2] << 16) | ((int) pixel[1] << 8) | (int) pixel[0];
}

static int dib_ensure_at_least(nu_dib_t *dib, int width, int height) {
    if (dib->dc && dib->width >= width && dib->height >= height) return 1;
    if (width < 1) width = 1;
    if (height < 1) height = 1;
    return dib_resize(dib, width, height);
}

static RECT full_clip(const nu_dib_t *dib) {
    RECT r;
    r.left = 0;
    r.top = 0;
    r.right = dib ? dib->width : 0;
    r.bottom = dib ? dib->height : 0;
    return r;
}

static naxui_affine_t current_transform(void) {
    if (g_ctm_depth <= 0) return naxui_affine_identity();
    return g_ctm[g_ctm_depth - 1];
}

static int clips_are_identity(void) {
    for (int i = 0; i < g_clip_depth; i++) {
        if (!naxui_affine_is_identity(g_clip[i].transform)) return 0;
    }
    return 1;
}

static int clamped_coord(double value, int round_up) {
    double rounded = round_up ? ceil(value) : floor(value);
    if (!isfinite(rounded)) return 0;
    if (rounded <= (double) INT_MIN) return INT_MIN;
    if (rounded >= (double) INT_MAX) return INT_MAX;
    return (int) rounded;
}

static RECT transformed_local_aabb(double x, double y, double w, double h,
                                   naxui_affine_t m) {
    double px[4];
    double py[4];
    double min_x;
    double max_x;
    double min_y;
    double max_y;
    RECT out;
    if (naxui_affine_is_identity(m)) {
        min_x = x;
        min_y = y;
        max_x = x + w;
        max_y = y + h;
    } else {
        naxui_affine_apply_point(m, x, y, &px[0], &py[0]);
        naxui_affine_apply_point(m, x + w, y, &px[1], &py[1]);
        naxui_affine_apply_point(m, x, y + h, &px[2], &py[2]);
        naxui_affine_apply_point(m, x + w, y + h, &px[3], &py[3]);
        min_x = max_x = px[0];
        min_y = max_y = py[0];
        for (int i = 1; i < 4; i++) {
            if (px[i] < min_x) min_x = px[i];
            if (px[i] > max_x) max_x = px[i];
            if (py[i] < min_y) min_y = py[i];
            if (py[i] > max_y) max_y = py[i];
        }
    }
    out.left = clamped_coord(min_x, 0);
    out.top = clamped_coord(min_y, 0);
    out.right = clamped_coord(max_x, 1);
    out.bottom = clamped_coord(max_y, 1);
    return out;
}

static RECT intersect_rect(RECT a, RECT b) {
    RECT out;
    out.left = a.left > b.left ? a.left : b.left;
    out.top = a.top > b.top ? a.top : b.top;
    out.right = a.right < b.right ? a.right : b.right;
    out.bottom = a.bottom < b.bottom ? a.bottom : b.bottom;
    if (out.right < out.left) out.right = out.left;
    if (out.bottom < out.top) out.bottom = out.top;
    return out;
}

static RECT current_clip(void) {
    nu_dib_t *dib = active_dib();
    RECT out = full_clip(dib);
    for (int i = 0; i < g_clip_depth; i++) {
        RECT next = transformed_local_aabb(
            g_clip[i].x, g_clip[i].y, g_clip[i].w, g_clip[i].h,
            g_clip[i].transform);
        out = intersect_rect(out, next);
    }
    return out;
}

static void clip_reset(void) {
    g_clip_depth = 0;
    g_clip_overflow = 0;
    g_ctm_depth = 0;
    g_ctm_overflow = 0;
}

static int point_clipped(double screen_x, double screen_y) {
    for (int i = 0; i < g_clip_depth; i++) {
        double local_x;
        double local_y;
        if (!naxui_affine_invert_point(g_clip[i].transform, screen_x,
                                       screen_y, &local_x, &local_y)) {
            return 1;
        }
        if (local_x < g_clip[i].x || local_y < g_clip[i].y ||
            local_x >= g_clip[i].x + g_clip[i].w ||
            local_y >= g_clip[i].y + g_clip[i].h) {
            return 1;
        }
    }
    return 0;
}

static void blend_pixel(int x, int y, int r, int g, int b, int a) {
    nu_dib_t *dib = active_dib();
    if (!dib || !dib->bits) return;
    if (a <= 0) return;
    if (a > 255) a = 255;
    if (x < 0 || y < 0 || x >= dib->width || y >= dib->height) return;
    if (point_clipped((double) x + 0.5, (double) y + 0.5)) return;
    g_diag_blend_writes++;
    uint8_t *p = (uint8_t *) dib->bits +
                 (size_t) y * (size_t) dib->width * 4U +
                 (size_t) x * 4U;
    if (a == 255) {
        p[0] = (uint8_t) b;
        p[1] = (uint8_t) g;
        p[2] = (uint8_t) r;
        p[3] = 255;
        return;
    }
    p[0] = (uint8_t) ((b * a + p[0] * (255 - a)) / 255);
    p[1] = (uint8_t) ((g * a + p[1] * (255 - a)) / 255);
    p[2] = (uint8_t) ((r * a + p[2] * (255 - a)) / 255);
    p[3] = 255;
}

static void diag_clip_stack(const char *where, double x, double y,
                            double w, double h) {
    if (!g_snapshot || !nu_diag_enabled()) return;
    fprintf(stderr,
            "[gdi] %s rect=%.3f,%.3f %.3fx%.3f depth=%d overflow=%d "
            "ctm_depth=%d\n",
            where, x, y, w, h, g_clip_depth, g_clip_overflow, g_ctm_depth);
    for (int i = 0; i < g_clip_depth && i < NU_CLIP_MAX; i++) {
        fprintf(stderr,
                "[gdi]   clip[%d] x=%.3f y=%.3f w=%.3f h=%.3f transform=%d "
                "coeff=%lld,%lld,%lld,%lld,%lld,%lld\n",
                i, g_clip[i].x, g_clip[i].y, g_clip[i].w, g_clip[i].h,
                !naxui_affine_is_identity(g_clip[i].transform),
                (long long) g_clip[i].transform.a,
                (long long) g_clip[i].transform.b,
                (long long) g_clip[i].transform.c,
                (long long) g_clip[i].transform.d,
                (long long) g_clip[i].transform.tx,
                (long long) g_clip[i].transform.ty);
    }
}

static int inside_round_rect(double px, double py, double x, double y,
                             double w, double h, double radius) {
    double cx;
    double cy;
    double dx;
    double dy;
    if (px < x || py < y || px >= x + w || py >= y + h) return 0;
    if (radius <= 0.0 || w <= 0.0 || h <= 0.0) return 1;
    if (radius > w * 0.5) radius = w * 0.5;
    if (radius > h * 0.5) radius = h * 0.5;
    if (px < x + radius) {
        cx = x + radius;
    } else if (px > x + w - radius) {
        cx = x + w - radius;
    } else {
        return 1;
    }
    if (py < y + radius) {
        cy = y + radius;
    } else if (py > y + h - radius) {
        cy = y + h - radius;
    } else {
        return 1;
    }
    dx = px - cx;
    dy = py - cy;
    return dx * dx + dy * dy <= radius * radius;
}

static void unpack_rgb(int rgb, int *r, int *g, int *b) {
    *r = (rgb >> 16) & 0xff;
    *g = (rgb >> 8) & 0xff;
    *b = rgb & 0xff;
}

static int utf8_has_wide(const char *text) {
    const unsigned char *p = (const unsigned char *) text;
    while (p && *p) {
        if (*p >= 0x80) return 1;
        p++;
    }
    return 0;
}

static int utf8_to_utf16(const char *text, wchar_t *out, int capacity) {
    int length;
    if (!text || !out || capacity <= 0) return 0;
    if (capacity > 0) out[0] = 0;
    length = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text, -1,
                                 out, capacity);
    if (length == 0)
        length = MultiByteToWideChar(CP_UTF8, 0, text, -1, out, capacity);
    if (length == 0) return 0;
    return length - 1;
}

static int utf8_codepoint_at(const char *text, int at, int *width) {
    const unsigned char *p = (const unsigned char *) text + at;
    unsigned char ch = *p;
    if (ch < 0x80) {
        *width = 1;
        return (int) ch;
    }
    if ((ch & 0xe0) == 0xc0) {
        *width = 2;
        if (!p[1]) return 0;
        return ((int) (ch & 0x1f) << 6) | (int) (p[1] & 0x3f);
    }
    if ((ch & 0xf0) == 0xe0) {
        *width = 3;
        if (!p[1] || !p[2]) return 0;
        return ((int) (ch & 0x0f) << 12) |
               ((int) (p[1] & 0x3f) << 6) |
               (int) (p[2] & 0x3f);
    }
    if ((ch & 0xf8) == 0xf0) {
        *width = 4;
        if (!p[1] || !p[2] || !p[3]) return 0;
        return ((int) (ch & 0x07) << 18) |
               ((int) (p[1] & 0x3f) << 12) |
               ((int) (p[2] & 0x3f) << 6) |
               (int) (p[3] & 0x3f);
    }
    *width = 1;
    return (int) ch;
}

static int utf8_to_utf16_units_between(const char *text, int start, int end) {
    int length;
    int at = 0;
    int units = 0;
    if (!text) return 0;
    length = (int) strlen(text);
    if (start < 0) start = 0;
    if (end > length) end = length;
    if (end < start) end = start;
    while (at < length && at < end) {
        int width = 1;
        int codepoint = utf8_codepoint_at(text, at, &width);
        if (at >= start) units += codepoint >= 0x10000 ? 2 : 1;
        if (width < 1) width = 1;
        at += width;
    }
    return units;
}

static int utf16_units_to_utf8_bytes(const char *text, int units) {
    int length;
    int at = 0;
    int seen = 0;
    if (!text) return 0;
    length = (int) strlen(text);
    if (units <= 0) return 0;
    while (at < length) {
        int width = 1;
        int codepoint = utf8_codepoint_at(text, at, &width);
        int step = codepoint >= 0x10000 ? 2 : 1;
        if (seen + step > units) return at;
        seen += step;
        if (width < 1) width = 1;
        at += width;
        if (seen >= units) return at;
    }
    return length;
}

static int utf8_text_utf16_length(const char *text) {
    if (!text) return 0;
    return utf8_to_utf16_units_between(text, 0, (int) strlen(text));
}

static char *utf8_slice_utf16(const char *text, int start_units, int end_units) {
    int length;
    int start;
    int end;
    char *out;
    if (!text) {
        out = (char *) malloc(1U);
        if (out) out[0] = 0;
        return out;
    }
    length = (int) strlen(text);
    start = utf16_units_to_utf8_bytes(text, start_units);
    end = utf16_units_to_utf8_bytes(text, end_units);
    if (start < 0) start = 0;
    if (end > length) end = length;
    if (end < start) end = start;
    out = (char *) malloc((size_t) (end - start) + 1U);
    if (!out) return NULL;
    memcpy(out, text + start, (size_t) (end - start));
    out[end - start] = 0;
    return out;
}

// Weight is the CSS integer scale; GDI only takes the FW_* steps, so the
// nearest one is picked and cached against the requested value.
static int fw_weight(int weight) {
    if (weight <= 0 || weight < 450) return FW_NORMAL;
    if (weight < 550) return FW_MEDIUM;
    if (weight < 650) return FW_SEMIBOLD;
    return FW_BOLD;
}

static HFONT font_for(int size, int weight, int italic, int wide) {
    int i;
    if (size < 1) size = 14;
    if (size > 256) size = 256;
    if (weight <= 0) weight = 400;
    italic = italic ? 1 : 0;
    wide = wide ? 1 : 0;
    for (i = 0; i < g_font_count; i++) {
        if (g_fonts[i].size == size && g_fonts[i].bold == weight &&
            g_fonts[i].italic == italic && g_fonts[i].wide == wide) {
            return g_fonts[i].font;
        }
    }
    if (g_font_count >= NU_FONT_CACHE) return NULL;
    LOGFONTW lf;
    memset(&lf, 0, sizeof(lf));
    lf.lfHeight = -size;
    lf.lfWeight = fw_weight(weight);
    lf.lfItalic = italic ? TRUE : FALSE;
    lf.lfCharSet = DEFAULT_CHARSET;
    lf.lfOutPrecision = OUT_DEFAULT_PRECIS;
    lf.lfClipPrecision = CLIP_DEFAULT_PRECIS;
    lf.lfQuality = CLEARTYPE_QUALITY;
    lf.lfPitchAndFamily = DEFAULT_PITCH | FF_DONTCARE;
    wcscpy(lf.lfFaceName, wide ? L"Microsoft YaHei UI" : L"Segoe UI");
    HFONT font = CreateFontIndirectW(&lf);
    if (!font) {
        wcscpy(lf.lfFaceName, L"Segoe UI");
        font = CreateFontIndirectW(&lf);
    }
    if (!font) return NULL;
    g_fonts[g_font_count].size = size;
    g_fonts[g_font_count].bold = weight;
    g_fonts[g_font_count].italic = italic;
    g_fonts[g_font_count].wide = wide;
    g_fonts[g_font_count].font = font;
    g_font_count++;
    return font;
}

static HDC metrics_dc(void) {
    if (g_metrics_dc) return g_metrics_dc;
    g_metrics_dc = CreateCompatibleDC(NULL);
    if (!g_metrics_dc) return NULL;
    g_metrics_bitmap = CreateBitmap(1, 1, 1, 32, NULL);
    if (g_metrics_bitmap)
        g_metrics_previous = SelectObject(g_metrics_dc, g_metrics_bitmap);
    return g_metrics_dc;
}

static void event_clear(nu_event_t *event) {
    memset(event, 0, sizeof(*event));
}

static void event_push_raw(int window_id, const nu_event_t *event) {
    nu_event_t tagged = *event;
    tagged.window_id = window_id;
    if (g_queue_count >= NU_EVENT_QUEUE) {
        // Drop the oldest event rather than blocking the window procedure.
        g_queue_head = (g_queue_head + 1) % NU_EVENT_QUEUE;
        g_queue_count--;
    }
    g_queue[g_queue_tail] = tagged;
    g_queue_tail = (g_queue_tail + 1) % NU_EVENT_QUEUE;
    g_queue_count++;
}

static void event_push(int window_id, const nu_event_t *event) {
    if (window_id < 0 || window_id >= NU_MAX_WINDOWS) return;
    event_push_raw(window_id, event);
}

static void event_push_quit(void) {
    nu_event_t event;
    event_clear(&event);
    event.code = NU_EVENT_QUIT;
    event_push_raw(-1, &event);
}

static int event_meta_down(void) {
    return ((GetKeyState(VK_LWIN) & 0x8000) ||
            (GetKeyState(VK_RWIN) & 0x8000))
               ? 1
               : 0;
}

static void event_fill_modifiers(nu_event_t *event) {
    event->shift = (GetKeyState(VK_SHIFT) & 0x8000) ? 1 : 0;
    event->ctrl = (GetKeyState(VK_CONTROL) & 0x8000) ? 1 : 0;
    event->alt = (GetKeyState(VK_MENU) & 0x8000) ? 1 : 0;
    event->meta = event_meta_down();
}

static void event_push_key_ex(int window_id, int code, int key, int repeat) {
    nu_event_t event;
    event_clear(&event);
    event.code = code;
    event.key = key;
    event_fill_modifiers(&event);
    event.repeat = repeat ? 1 : 0;
    event_push(window_id, &event);
}

static void event_push_key(int window_id, int key) {
    event_push_key_ex(window_id, 3, key, 0);
}

static void event_key_token_clear(int window_id, int vkey) {
    if (window_id < 0 || window_id >= NU_MAX_WINDOWS) return;
    g_key_tokens[window_id][vkey & 0xff] = 0;
}

static void event_key_token_store(int window_id, int vkey, int token) {
    if (window_id < 0 || window_id >= NU_MAX_WINDOWS) return;
    g_key_tokens[window_id][vkey & 0xff] = token;
}

static int event_key_token_take(int window_id, int vkey) {
    int token;
    if (window_id < 0 || window_id >= NU_MAX_WINDOWS) return 0;
    token = g_key_tokens[window_id][vkey & 0xff];
    g_key_tokens[window_id][vkey & 0xff] = 0;
    return token;
}

static void event_push_physical_key_down(int window_id, int vkey, int token,
                                         int repeat) {
    if (token == 0) return;
    event_key_token_store(window_id, vkey, token);
    event_push_key_ex(window_id, 3, token, repeat);
}

static void event_push_key_up(int window_id, int vkey) {
    int token = event_key_token_take(window_id, vkey);
    if (token == 0) return;
    event_push_key_ex(window_id, NU_EVENT_KEY_UP, token, 0);
}

static void event_push_text_w(int window_id, const wchar_t *text) {
    nu_event_t event;
    int bytes;
    event_clear(&event);
    if (!text || !*text) return;
    bytes = WideCharToMultiByte(CP_UTF8, 0, text, -1, event.text,
                                NU_EVENT_MAX_TEXT, NULL, NULL);
    if (bytes <= 1) return;
    event.code = 4;
    if (getenv("NAXUI_TRACE_IME")) {
        fprintf(stderr, "native: text event utf8=<%s>\n", event.text);
        fflush(stderr);
    }
    event_push(window_id, &event);
}

static void event_push_click(int window_id, int x, int y) {
    nu_event_t event;
    event_clear(&event);
    event.code = 1;
    event.x = x;
    event.y = y;
    event_fill_modifiers(&event);
    event_push(window_id, &event);
}

static void event_push_drag(int window_id, int x, int y) {
    nu_event_t event;
    event_clear(&event);
    event.code = 13;
    event.x = x;
    event.y = y;
    event_fill_modifiers(&event);
    event_push(window_id, &event);
}

static void event_push_drag_end(int window_id) {
    nu_event_t event;
    event_clear(&event);
    event.code = 12;
    event_push(window_id, &event);
}

static void event_push_scroll(int window_id, int x, int y, int amount,
                              int amount_x) {
    nu_event_t event;
    event_clear(&event);
    event.code = 5;
    event.x = x;
    event.y = y;
    event.scroll = amount;
    event.scroll_x = amount_x;
    event_push(window_id, &event);
}

static void event_push_resize(int window_id, int width, int height) {
    nu_event_t event;
    event_clear(&event);
    event.code = 7;
    event.width = width;
    event.height = height;
    event_push(window_id, &event);
}

static void event_push_close(int window_id) {
    nu_event_t event;
    event_clear(&event);
    event.code = 2;
    event_push(window_id, &event);
}

static void event_push_paste(int window_id, const char *text) {
    nu_event_t event;
    event_clear(&event);
    if (!text || !*text) return;
    snprintf(event.text, sizeof(event.text), "%s", text);
    event.code = 6;
    event_push(window_id, &event);
}

static void event_push_redraw(int window_id) {
    nu_event_t event;
    event_clear(&event);
    event.code = 8;
    event_push(window_id, &event);
}

static void event_push_desktop(int window_id, int token, int kind) {
    nu_event_t event;
    event_clear(&event);
    event.code = 11;
    event.key = token;
    event.scroll = kind;
    event_push(window_id, &event);
}

static void event_push_pointer_move(int window_id, int x, int y) {
    nu_event_t event;
    if (g_queue_count > 0) {
        int previous = (g_queue_tail + NU_EVENT_QUEUE - 1) % NU_EVENT_QUEUE;
        if (g_queue[previous].code == NU_EVENT_POINTER_MOVE &&
            g_queue[previous].window_id == window_id) {
            g_queue[previous].x = x;
            g_queue[previous].y = y;
            return;
        }
    }
    event_clear(&event);
    event.code = NU_EVENT_POINTER_MOVE;
    event.x = x;
    event.y = y;
    event_push(window_id, &event);
}

static void event_push_pointer_leave(int window_id) {
    nu_event_t event;
    event_clear(&event);
    event.code = NU_EVENT_POINTER_LEAVE;
    event_push(window_id, &event);
}

static void event_push_pointer_blur(int window_id) {
    nu_event_t event;
    event_clear(&event);
    event.code = NU_EVENT_POINTER_BLUR;
    event_push(window_id, &event);
}

static void nui_copy_wide_path(const wchar_t *wide) {
    g_desktop_last_path[0] = 0;
    if (!wide || !wide[0]) return;
    if (!WideCharToMultiByte(CP_UTF8, 0, wide, -1, g_desktop_last_path,
                             NU_DESKTOP_PATH_MAX, NULL, NULL)) {
        g_desktop_last_path[0] = 0;
    }
}

static char *nui_copy_text(const char *text) {
    size_t length;
    char *copy;
    if (!text) text = "";
    length = strlen(text);
    copy = (char *) malloc(length + 1U);
    if (!copy) return NULL;
    memcpy(copy, text, length + 1U);
    return copy;
}

static void nui_unescape_field(const char *input, char *output, int capacity) {
    int at = 0;
    if (!output || capacity < 1) return;
    if (!input) {
        output[0] = 0;
        return;
    }
    while (*input && at + 1 < capacity) {
        if (*input == '\\' && input[1]) {
            input++;
            if (*input == 't') output[at++] = '\t';
            else if (*input == 'n') output[at++] = '\n';
            else if (*input == 'r') output[at++] = '\r';
            else output[at++] = *input;
            input++;
        } else {
            output[at++] = *input++;
        }
    }
    output[at] = 0;
}

static int nui_split_tabs(char *line, char **fields, int max_fields) {
    int count = 0;
    char *at;
    if (!line || max_fields < 1) return 0;
    fields[count++] = line;
    for (at = line; *at && count < max_fields; at++) {
        if (*at == '\t') {
            *at = 0;
            fields[count++] = at + 1;
        }
    }
    return count;
}

static UINT nui_win_vk(int key_code) {
    if (key_code >= 'a' && key_code <= 'z') return (UINT) (key_code - 32);
    if (key_code >= 'A' && key_code <= 'Z') return (UINT) key_code;
    if (key_code >= '0' && key_code <= '9') return (UINT) key_code;
    switch (key_code) {
        case 1000: return VK_LEFT;
        case 1001: return VK_RIGHT;
        case 1002: return VK_UP;
        case 1003: return VK_DOWN;
        case 1004: return VK_HOME;
        case 1005: return VK_END;
        case 1006: return VK_PRIOR;
        case 1007: return VK_NEXT;
        case 1008: return VK_DELETE;
        case 1009: return VK_ESCAPE;
        case 1010: return VK_TAB;
        case 1011: return VK_RETURN;
        case 1012: return VK_SPACE;
        case 1013: return VK_BACK;
        default:
            break;
    }
    if (key_code >= 1100 && key_code <= 1119) {
        return (UINT) (VK_F1 + (key_code - 1100));
    }
    return 0;
}

static void nui_accel_display(int flags, int key_code, wchar_t *out, int capacity) {
    wchar_t key[32];
    int at = 0;
    if (!out || capacity < 1) return;
    out[0] = 0;
    if (flags & (1 | 2 | 16)) {
        at += swprintf(out + at, (size_t) (capacity - at), L"Ctrl+");
    }
    if (flags & 4) {
        at += swprintf(out + at, (size_t) (capacity - at), L"Alt+");
    }
    if (flags & 8) {
        at += swprintf(out + at, (size_t) (capacity - at), L"Shift+");
    }
    key[0] = 0;
    if (key_code >= 'a' && key_code <= 'z') {
        key[0] = (wchar_t) (key_code - 32);
        key[1] = 0;
    } else if (key_code >= '0' && key_code <= '9') {
        key[0] = (wchar_t) key_code;
        key[1] = 0;
    } else if (key_code >= 'A' && key_code <= 'Z') {
        key[0] = (wchar_t) key_code;
        key[1] = 0;
    } else if (key_code >= 1000 && key_code <= 1013) {
        const wchar_t *names[] = {
            L"Left", L"Right", L"Up", L"Down", L"Home", L"End",
            L"PageUp", L"PageDown", L"Delete", L"Escape", L"Tab",
            L"Enter", L"Space", L"Backspace",
        };
        wcscpy(key, names[key_code - 1000]);
    } else if (key_code >= 1100 && key_code <= 1119) {
        swprintf(key, 32, L"F%d", key_code - 1099);
    }
    if (key[0]) wcscat(out, key);
    if (at < 0) out[0] = 0;
}

static void nui_add_accel(int flags, int key_code, int command) {
    ACCEL *accel;
    UINT vk;
    if (command <= 0 || g_desktop_accel_count >= NU_DESKTOP_ACCEL_MAX) return;
    vk = nui_win_vk(key_code);
    if (!vk) return;
    accel = &g_desktop_accels[g_desktop_accel_count++];
    accel->fVirt = FVIRTKEY;
    if (flags & (1 | 2 | 16)) accel->fVirt |= FCONTROL;
    if (flags & 4) accel->fVirt |= FALT;
    if (flags & 8) accel->fVirt |= FSHIFT;
    accel->key = (WORD) vk;
    accel->cmd = (WORD) command;
}

static int nui_dispatch_desktop_command(int command) {
    int window_id = nui_focus_window_id();
    if (command == NU_DESKTOP_CMD_APP_ABOUT) {
        MessageBoxW(g_hwnd, L"NaxUI desktop services", L"About NaxUI",
                    MB_OK | MB_ICONINFORMATION);
        return 1;
    }
    if (command == NU_DESKTOP_CMD_APP_QUIT) {
        if (g_hwnd) PostMessageW(g_hwnd, WM_CLOSE, 0, 0);
        return 1;
    }
    if (command == NU_DESKTOP_CMD_EDIT_CUT) {
        event_push_key(window_id, 1021);
        return 1;
    }
    if (command == NU_DESKTOP_CMD_EDIT_COPY) {
        event_push_key(window_id, 1020);
        return 1;
    }
    if (command == NU_DESKTOP_CMD_EDIT_PASTE) {
        event_push_key(window_id, 1022);
        return 1;
    }
    if (command == NU_DESKTOP_CMD_EDIT_SELECT_ALL) {
        event_push_key(window_id, 1010);
        return 1;
    }
    if (command >= NU_DESKTOP_CMD_BASE) {
        event_push_desktop(window_id, command - NU_DESKTOP_CMD_BASE, 0);
        return 1;
    }
    return 0;
}

static int nui_append_menu_model(HMENU root, const char *model) {
    HMENU stack[NU_DESKTOP_MENU_DEPTH_MAX];
    char *copy;
    char *cursor;
    int i;
    if (!root) return 0;
    for (i = 0; i < NU_DESKTOP_MENU_DEPTH_MAX; i++) stack[i] = NULL;
    stack[0] = root;
    if (!model || !model[0]) return 1;
    copy = nui_copy_text(model);
    if (!copy) return 0;
    cursor = copy;
    while (cursor && cursor[0]) {
        char *line = cursor;
        char *newline = strchr(cursor, '\n');
        char *fields[9];
        int count;
        int depth;
        int kind;
        int token;
        int checked;
        int disabled;
        int flags;
        int key_code;
        char id[512];
        char label[2048];
        wchar_t wide_label[1200];
        wchar_t wide_key[64];
        wchar_t wide_full[1400];
        UINT command = 0;
        UINT menu_flags = MF_STRING;
        HMENU parent;
        HMENU submenu = NULL;

        if (newline) {
            *newline = 0;
            cursor = newline + 1;
        } else {
            cursor = NULL;
        }
        if (!line[0]) continue;
        count = nui_split_tabs(line, fields, 9);
        if (count < 9) {
            free(copy);
            return 0;
        }
        depth = atoi(fields[0]);
        kind = atoi(fields[1]);
        token = atoi(fields[2]);
        checked = atoi(fields[3]);
        disabled = atoi(fields[4]);
        flags = atoi(fields[5]);
        key_code = atoi(fields[6]);
        nui_unescape_field(fields[7], id, sizeof(id));
        nui_unescape_field(fields[8], label, sizeof(label));
        if (depth < 0 || depth >= NU_DESKTOP_MENU_DEPTH_MAX) {
            free(copy);
            return 0;
        }
        parent = stack[depth];
        if (!parent) {
            free(copy);
            return 0;
        }
        if (kind == 3) {
            AppendMenuW(parent, MF_SEPARATOR, 0, NULL);
            continue;
        }
        if (token > 0) {
            command = (UINT) (NU_DESKTOP_CMD_BASE + token);
        }
        if (!utf8_to_utf16(label, wide_label, 1200)) {
            wide_label[0] = 0;
        }
        nui_accel_display(flags, key_code, wide_key, 64);
        if (wide_key[0]) {
            wcscpy(wide_full, wide_label);
            wcscat(wide_full, L"\t");
            wcscat(wide_full, wide_key);
            wcscpy(wide_label, wide_full);
        }
        if (kind == 4) {
            submenu = CreatePopupMenu();
            if (!submenu) {
                free(copy);
                return 0;
            }
            if (disabled) menu_flags |= MF_GRAYED;
            AppendMenuW(parent, MF_POPUP | menu_flags, (UINT_PTR) submenu,
                        wide_label);
            for (i = depth + 2; i < NU_DESKTOP_MENU_DEPTH_MAX; i++)
                stack[i] = NULL;
            stack[depth + 1] = submenu;
            continue;
        }
        if (checked) menu_flags |= MF_CHECKED;
        if (disabled) menu_flags |= MF_GRAYED;
        if (!AppendMenuW(parent, menu_flags, command, wide_label)) {
            free(copy);
            return 0;
        }
        if (command > 0 && flags && key_code > 0) {
            nui_add_accel(flags, key_code, (int) command);
        }
    }
    free(copy);
    return 1;
}

static void nui_destroy_accel(void) {
    if (g_desktop_accel) {
        DestroyAcceleratorTable(g_desktop_accel);
        g_desktop_accel = NULL;
    }
    g_desktop_accel_count = 0;
}

static HMENU nui_create_standard_app_menu(void) {
    HMENU menu = CreatePopupMenu();
    if (!menu) return NULL;
    AppendMenuW(menu, MF_STRING, NU_DESKTOP_CMD_APP_ABOUT, L"About NaxUI");
    AppendMenuW(menu, MF_SEPARATOR, 0, NULL);
    AppendMenuW(menu, MF_STRING, NU_DESKTOP_CMD_APP_QUIT, L"Quit\tAlt+F4");
    return menu;
}

static HMENU nui_create_standard_edit_menu(void) {
    HMENU menu = CreatePopupMenu();
    if (!menu) return NULL;
    AppendMenuW(menu, MF_STRING, NU_DESKTOP_CMD_EDIT_CUT, L"Cut\tCtrl+X");
    AppendMenuW(menu, MF_STRING, NU_DESKTOP_CMD_EDIT_COPY, L"Copy\tCtrl+C");
    AppendMenuW(menu, MF_STRING, NU_DESKTOP_CMD_EDIT_PASTE, L"Paste\tCtrl+V");
    AppendMenuW(menu, MF_SEPARATOR, 0, NULL);
    AppendMenuW(menu, MF_STRING, NU_DESKTOP_CMD_EDIT_SELECT_ALL,
                L"Select All\tCtrl+A");
    return menu;
}

static int nui_show_context_menu(int x, int y) {
    POINT point;
    UINT command;
    if (!g_desktop_context_menu || !g_hwnd) return 0;
    point.x = x;
    point.y = y;
    ClientToScreen(g_hwnd, &point);
    SetForegroundWindow(g_hwnd);
    command = TrackPopupMenu(
        g_desktop_context_menu,
        TPM_RETURNCMD | TPM_NONOTIFY | TPM_RIGHTBUTTON |
            TPM_LEFTALIGN | TPM_TOPALIGN,
        point.x, point.y, 0, g_hwnd, NULL);
    if (command) (void) nui_dispatch_desktop_command((int) command);
    return 1;
}

int nu_desktop_supported(int service) {
    switch (service) {
        case NU_DESKTOP_SERVICE_MENU:
        case NU_DESKTOP_SERVICE_DIALOG:
            return g_hwnd ? 1 : 0;
        case NU_DESKTOP_SERVICE_HOTKEY:
            return g_hwnd ? 1 : 0;
        case NU_DESKTOP_SERVICE_TRAY:
            return 1;
        case NU_DESKTOP_SERVICE_NOTIFICATION:
            return 0;
        case NU_DESKTOP_SERVICE_DEEP_LINK:
        case NU_DESKTOP_SERVICE_RECENT_DOCUMENTS:
        case NU_DESKTOP_SERVICE_START_AT_LOGIN:
        case NU_DESKTOP_SERVICE_SINGLE_INSTANCE:
        case NU_DESKTOP_SERVICE_RELAUNCH:
        case NU_DESKTOP_SERVICE_DOCK_MENU:
            return 0;
        default:
            return 0;
    }
}

const char *nu_desktop_blocker(int service) {
    switch (service) {
        case NU_DESKTOP_SERVICE_MENU:
            return g_hwnd ? "" : "Win32 menus require an open native window";
        case NU_DESKTOP_SERVICE_DIALOG:
            if (!g_hwnd) return "Win32 dialogs require an open native window";
            return g_desktop_dialog_blocker;
        case NU_DESKTOP_SERVICE_HOTKEY:
            return g_hwnd ? "" : "RegisterHotKey requires a Win32 window handle";
        case NU_DESKTOP_SERVICE_TRAY:
            return g_tray_blocker;
        case NU_DESKTOP_SERVICE_NOTIFICATION:
            return "Win32 toast notifications require a packaged app identity "
                   "and WinRT/AppUserModelID integration; this raw Win32 binary "
                   "does not deliver them";
        case NU_DESKTOP_SERVICE_DEEP_LINK:
            return "Win32 URL deep links require a registered naxui: URL "
                   "handler and a single-instance handoff (WM_COPYDATA or "
                   "named IPC) to the running process; this raw Win32 binary "
                   "has neither packaging nor a handoff channel";
        case NU_DESKTOP_SERVICE_RECENT_DOCUMENTS:
            return "Win32 recent documents require SHAddToRecentDocs and a "
                   "real shell jump-list/recent-store integration; this "
                   "backend does not implement or verify that store";
        case NU_DESKTOP_SERVICE_START_AT_LOGIN:
            return "Win32 start-at-login requires a per-user HKCU Run entry "
                   "with a tested disable/cleanup path; this backend does not "
                   "implement a verified login-item mechanism";
        case NU_DESKTOP_SERVICE_SINGLE_INSTANCE:
            return "Win32 single-instance handoff requires a per-user named "
                   "pipe or WM_COPYDATA channel plus a registered .naxdoc "
                   "ProgID/installer app identity; this raw Win32 build has "
                   "neither registry registration nor an IPC primary/secondary "
                   "handoff";
        case NU_DESKTOP_SERVICE_RELAUNCH:
            return "Win32 relaunch requires a packaged AppUserModelID and a "
                   "detached helper that waits for the old PID before shell "
                   "launch; this raw Win32 build has no packaged identity";
        case NU_DESKTOP_SERVICE_DOCK_MENU:
            return "Windows jump lists require ICustomDestinationList, a stable "
                   "AppUserModelID, and shell GUI verification; this backend "
                   "does not implement them";
        default:
            return "unknown desktop service";
    }
}

int nu_desktop_set_menu(int menu_kind, const char *model) {
    HMENU menu;
    HMENU app_menu;
    HMENU edit_menu;
    if (!g_hwnd) return 0;
    if (menu_kind == NU_DESKTOP_MENU_BAR) {
        menu = CreatePopupMenu();
        if (!menu) return 0;
        app_menu = nui_create_standard_app_menu();
        edit_menu = nui_create_standard_edit_menu();
        if (!app_menu || !edit_menu) {
            if (app_menu) DestroyMenu(app_menu);
            if (edit_menu) DestroyMenu(edit_menu);
            DestroyMenu(menu);
            return 0;
        }
        AppendMenuW(menu, MF_POPUP, (UINT_PTR) app_menu, L"NaxUI");
        AppendMenuW(menu, MF_POPUP, (UINT_PTR) edit_menu, L"Edit");
        nui_destroy_accel();
        if (!nui_append_menu_model(menu, model)) {
            DestroyMenu(menu);
            return 0;
        }
        if (g_desktop_menu_bar) {
            SetMenu(g_hwnd, NULL);
            DestroyMenu(g_desktop_menu_bar);
        }
        g_desktop_menu_bar = menu;
        SetMenu(g_hwnd, g_desktop_menu_bar);
        DrawMenuBar(g_hwnd);
        if (g_desktop_accel_count > 0) {
            g_desktop_accel = CreateAcceleratorTableW(
                g_desktop_accels, g_desktop_accel_count);
        }
        return 1;
    }
    if (menu_kind == NU_DESKTOP_MENU_CONTEXT) {
        menu = CreatePopupMenu();
        if (!menu) return 0;
        nui_destroy_accel();
        if (!nui_append_menu_model(menu, model)) {
            DestroyMenu(menu);
            return 0;
        }
        if (g_desktop_context_menu) DestroyMenu(g_desktop_context_menu);
        g_desktop_context_menu = menu;
        return 1;
    }
    return 0;
}

int nu_desktop_popup_context_menu(int x, int y) {
    return nui_show_context_menu(x, y);
}

const char *nu_desktop_last_path(void) {
    return g_desktop_last_path;
}

static void nui_filter_from_extensions(const char *extensions, wchar_t *filter,
                                       int capacity) {
    const char *at = extensions;
    int used = 0;
    if (capacity < 8) return;
    wcscpy(filter, L"Supported files");
    used = (int) wcslen(filter) + 1;
    while (*at && used + 8 < capacity) {
        const char *start = at;
        const char *end;
        wchar_t ext[64];
        int n;
        while (*at && *at != ',' && *at != ';' && *at != ' ') at++;
        end = at;
        while (start < end && (*start == '.' || *start == '*' || *start == ' '))
            start++;
        if (end > start) {
            n = (int) (end - start);
            if (n > 60) n = 60;
            {
                char ascii[64];
                int i;
                for (i = 0; i < n; i++) ascii[i] = start[i];
                ascii[n] = 0;
                utf8_to_utf16(ascii, ext, 64);
            }
            if (ext[0]) {
                int written = swprintf(filter + used,
                                       (size_t) (capacity - used), L"*.%s;", ext);
                if (written < 0) break;
                used += written;
            }
        }
        while (*at == ',' || *at == ';' || *at == ' ') at++;
    }
    if (used == (int) wcslen(L"Supported files") + 1) {
        wcscpy(filter + used, L"*.*");
        used += 4;
    }
    filter[used++] = 0;
    filter[used] = 0;
}

static void nui_wide_title(const char *title, const wchar_t *fallback,
                           wchar_t *out, int capacity) {
    if (!title || !title[0] || !utf8_to_utf16(title, out, capacity)) {
        wcscpy(out, fallback);
    }
}

static void nui_dialog_clear_error(void);
static void nui_dialog_set_error(const char *message);

int nu_desktop_open_file(const char *title, const char *extensions) {
    OPENFILENAMEW ofn;
    wchar_t path[NU_DESKTOP_PATH_MAX];
    wchar_t filter[2048];
    wchar_t title_wide[512];
    DWORD error;
    nui_dialog_clear_error();
    if (!g_hwnd) {
        nui_dialog_set_error("Win32 file dialogs require an open window");
        return 0;
    }
    memset(&ofn, 0, sizeof(ofn));
    memset(path, 0, sizeof(path));
    nui_filter_from_extensions(extensions, filter, 2048);
    nui_wide_title(title, L"Open File", title_wide, 512);
    ofn.lStructSize = sizeof(ofn);
    ofn.hwndOwner = g_hwnd;
    ofn.lpstrFilter = filter;
    ofn.lpstrFile = path;
    ofn.nMaxFile = NU_DESKTOP_PATH_MAX;
    ofn.lpstrTitle = title_wide;
    ofn.Flags = OFN_FILEMUSTEXIST | OFN_PATHMUSTEXIST | OFN_NOCHANGEDIR |
                OFN_EXPLORER;
    if (!GetOpenFileNameW(&ofn)) {
        g_desktop_last_path[0] = 0;
        error = CommDlgExtendedError();
        if (error) {
            char message[160];
            snprintf(message, sizeof(message),
                     "GetOpenFileNameW failed with CommDlgExtendedError=0x%lx",
                     (unsigned long) error);
            nui_dialog_set_error(message);
        }
        return 0;
    }
    nui_copy_wide_path(path);
    return g_desktop_last_path[0] ? 1 : 0;
}

int nu_desktop_save_file(const char *title, const char *default_name,
                         const char *extensions) {
    OPENFILENAMEW ofn;
    wchar_t path[NU_DESKTOP_PATH_MAX];
    wchar_t filter[2048];
    wchar_t title_wide[512];
    int filter_len;
    DWORD error;
    nui_dialog_clear_error();
    if (!g_hwnd) {
        nui_dialog_set_error("Win32 file dialogs require an open window");
        return 0;
    }
    memset(&ofn, 0, sizeof(ofn));
    memset(path, 0, sizeof(path));
    nui_filter_from_extensions(extensions, filter, 2048);
    nui_wide_title(title, L"Save File", title_wide, 512);
    if (default_name && default_name[0])
        utf8_to_utf16(default_name, path, NU_DESKTOP_PATH_MAX);
    ofn.lStructSize = sizeof(ofn);
    ofn.hwndOwner = g_hwnd;
    ofn.lpstrFilter = filter;
    ofn.lpstrFile = path;
    ofn.nMaxFile = NU_DESKTOP_PATH_MAX;
    ofn.lpstrTitle = title_wide;
    ofn.Flags = OFN_OVERWRITEPROMPT | OFN_PATHMUSTEXIST | OFN_NOCHANGEDIR |
                OFN_EXPLORER;
    (void) filter_len;
    if (!GetSaveFileNameW(&ofn)) {
        g_desktop_last_path[0] = 0;
        error = CommDlgExtendedError();
        if (error) {
            char message[160];
            snprintf(message, sizeof(message),
                     "GetSaveFileNameW failed with CommDlgExtendedError=0x%lx",
                     (unsigned long) error);
            nui_dialog_set_error(message);
        }
        return 0;
    }
    nui_copy_wide_path(path);
    return g_desktop_last_path[0] ? 1 : 0;
}

static void nui_dialog_clear_error(void) {
    g_desktop_dialog_blocker[0] = 0;
}

static void nui_dialog_set_error(const char *message) {
    snprintf(g_desktop_dialog_blocker, sizeof(g_desktop_dialog_blocker), "%s",
             message && message[0] ? message : "native message dialog failed");
}

static int nui_split_button_lines(const char *buttons, wchar_t labels[][128],
                                  int max_labels) {
    const char *at = buttons ? buttons : "";
    int count = 0;
    while (at && *at && count < max_labels) {
        const char *end = strchr(at, '\n');
        const char *start = at;
        const char *finish = end ? end : at + strlen(at);
        while (start < finish && (*start == ' ' || *start == '\t')) start++;
        while (finish > start &&
               (finish[-1] == ' ' || finish[-1] == '\t')) {
            finish--;
        }
        if (finish > start) {
            char label[256];
            int length = (int) (finish - start);
            if (length > 255) length = 255;
            memcpy(label, start, (size_t) length);
            label[length] = 0;
            if (!utf8_to_utf16(label, labels[count], 128)) {
                labels[count][0] = 0;
            }
            if (labels[count][0]) count++;
        }
        at = end ? end + 1 : NULL;
    }
    if (count == 0) {
        wcscpy(labels[0], L"OK");
        count = 1;
    }
    return count;
}

typedef HRESULT (WINAPI *nui_taskdialog_indirect_fn)(
    const TASKDIALOGCONFIG *, int *, int *, BOOL *);

static nui_taskdialog_indirect_fn nui_taskdialog_indirect(void) {
    static int loaded;
    static nui_taskdialog_indirect_fn fn;
    HMODULE module;
    if (!loaded) {
        loaded = 1;
        module = LoadLibraryW(L"comctl32.dll");
        if (module) {
            fn = (nui_taskdialog_indirect_fn) (void *) GetProcAddress(
                module, "TaskDialogIndirect");
        }
    }
    return fn;
}

static int nui_message_with_task_dialog(int kind, const wchar_t *title,
                                        const wchar_t *message,
                                        wchar_t labels[][128], int count) {
    TASKDIALOGCONFIG config;
    TASKDIALOG_BUTTON buttons[8];
    nui_taskdialog_indirect_fn task_dialog = nui_taskdialog_indirect();
    int selected = 0;
    int i;
    if (!task_dialog || count < 1 || count > 8) return -1;
    memset(&config, 0, sizeof(config));
    memset(buttons, 0, sizeof(buttons));
    config.cbSize = sizeof(config);
    config.hwndParent = g_hwnd;
    config.dwFlags = TDF_ALLOW_DIALOG_CANCELLATION |
                     TDF_POSITION_RELATIVE_TO_WINDOW |
                     TDF_SIZE_TO_CONTENT;
    config.pszWindowTitle = title;
    config.pszMainInstruction = title;
    config.pszContent = message;
    config.pszMainIcon = kind == 2 ? TD_ERROR_ICON :
                         kind == 1 ? TD_WARNING_ICON : TD_INFORMATION_ICON;
    config.pButtons = buttons;
    config.cButtons = (UINT) count;
    config.nDefaultButton = 100;
    for (i = 0; i < count; i++) {
        buttons[i].nButtonID = 100 + i;
        buttons[i].pszButtonText = labels[i];
    }
    if (FAILED(task_dialog(&config, &selected, NULL, NULL))) {
        nui_dialog_set_error(
            "TaskDialogIndirect failed while displaying the message dialog");
        return -1;
    }
    if (selected >= 100 && selected < 100 + count) return selected - 100;
    return -1;
}

static int nui_message_with_message_box(const wchar_t *title,
                                        const wchar_t *message,
                                        wchar_t labels[][128], int count) {
    UINT flags;
    int result;
    if (count == 1 && wcscmp(labels[0], L"OK") == 0) {
        flags = MB_OK;
    } else if (count == 2 && wcscmp(labels[0], L"OK") == 0 &&
               wcscmp(labels[1], L"Cancel") == 0) {
        flags = MB_OKCANCEL;
    } else if (count == 2 && wcscmp(labels[0], L"Yes") == 0 &&
               wcscmp(labels[1], L"No") == 0) {
        flags = MB_YESNO;
    } else if (count == 3 && wcscmp(labels[0], L"Yes") == 0 &&
               wcscmp(labels[1], L"No") == 0 &&
               wcscmp(labels[2], L"Cancel") == 0) {
        flags = MB_YESNOCANCEL;
    } else if (count == 2 && wcscmp(labels[0], L"Retry") == 0 &&
               wcscmp(labels[1], L"Cancel") == 0) {
        flags = MB_RETRYCANCEL;
    } else if (count == 3 && wcscmp(labels[0], L"Abort") == 0 &&
               wcscmp(labels[1], L"Retry") == 0 &&
               wcscmp(labels[2], L"Ignore") == 0) {
        flags = MB_ABORTRETRYIGNORE;
    } else {
        nui_dialog_set_error(
            "custom message buttons require TaskDialogIndirect from "
            "comctl32 v6; this process loaded a comctl32 without it");
        return -1;
    }
    result = MessageBoxW(g_hwnd, message, title, flags);
    if (result == 0) return -1;
    if (flags == MB_OK) return 0;
    if (flags == MB_OKCANCEL) return result == IDOK ? 0 : 1;
    if (flags == MB_YESNO) return result == IDYES ? 0 : 1;
    if (flags == MB_YESNOCANCEL) {
        if (result == IDYES) return 0;
        if (result == IDNO) return 1;
        return 2;
    }
    if (flags == MB_RETRYCANCEL) return result == IDRETRY ? 0 : 1;
    if (flags == MB_ABORTRETRYIGNORE) {
        if (result == IDABORT) return 0;
        if (result == IDRETRY) return 1;
        if (result == IDIGNORE) return 2;
    }
    return -1;
}

int nu_desktop_message(int kind, const char *title, const char *message,
                       const char *buttons) {
    wchar_t title_wide[512];
    wchar_t message_wide[4096];
    wchar_t labels[8][128];
    int count;
    nui_dialog_clear_error();
    if (!g_hwnd) {
        nui_dialog_set_error("Win32 message dialogs require an open window");
        return -1;
    }
    nui_wide_title(title, L"NaxUI", title_wide, 512);
    if (!message || !message[0]) {
        message_wide[0] = 0;
    } else {
        utf8_to_utf16(message, message_wide, 4096);
    }
    count = nui_split_button_lines(buttons, labels, 8);
    g_desktop_message_result = nui_message_with_task_dialog(
        kind, title_wide, message_wide, labels, count);
    if (g_desktop_message_result < 0) {
        g_desktop_dialog_blocker[0] = 0;
        g_desktop_message_result = nui_message_with_message_box(
            title_wide, message_wide, labels, count);
    }
    return g_desktop_message_result;
}

int nu_desktop_message_result(void) {
    return g_desktop_message_result;
}

int nu_desktop_notify(const char *title, const char *body) {
    (void) title;
    (void) body;
    return 0;
}

static UINT nui_hotkey_modifiers(int primary, int ctrl, int alt, int shift,
                                 int command) {
    UINT modifiers = 0;
    if (primary || command) modifiers |= MOD_CONTROL;
    if (ctrl) modifiers |= MOD_CONTROL;
    if (alt) modifiers |= MOD_ALT;
    if (shift) modifiers |= MOD_SHIFT;
    return modifiers;
}

int nu_desktop_hotkey_register(int primary, int ctrl, int alt, int shift,
                               int command, int key_code, int token) {
    UINT vk;
    int i;
    int slot = -1;
    if (!g_hwnd || token <= 0) return 0;
    vk = nui_win_vk(key_code);
    if (!vk) return 0;
    for (i = 0; i < NU_DESKTOP_HOTKEY_MAX; i++) {
        if (g_desktop_hotkeys[i].used && g_desktop_hotkeys[i].token == token) {
            UnregisterHotKey(g_hwnd, token);
            g_desktop_hotkeys[i].used = 0;
        }
        if (!g_desktop_hotkeys[i].used && slot < 0) slot = i;
    }
    if (slot < 0) return 0;
    if (!RegisterHotKey(g_hwnd, token,
                        nui_hotkey_modifiers(primary, ctrl, alt, shift, command),
                        vk)) {
        return 0;
    }
    g_desktop_hotkeys[slot].token = token;
    g_desktop_hotkeys[slot].used = 1;
    return 1;
}

int nu_desktop_hotkey_unregister(int token) {
    int i;
    for (i = 0; i < NU_DESKTOP_HOTKEY_MAX; i++) {
        if (g_desktop_hotkeys[i].used && g_desktop_hotkeys[i].token == token) {
            UnregisterHotKey(g_hwnd, token);
            g_desktop_hotkeys[i].used = 0;
            return 1;
        }
    }
    return 0;
}

int nu_desktop_hotkey_count(void) {
    int i;
    int count = 0;
    for (i = 0; i < NU_DESKTOP_HOTKEY_MAX; i++) {
        if (g_desktop_hotkeys[i].used) count++;
    }
    return count;
}

static void nui_tray_notify_data(NOTIFYICONDATAW *data) {
    memset(data, 0, sizeof(*data));
    data->cbSize = sizeof(NOTIFYICONDATAW);
    data->hWnd = g_tray_hwnd;
    data->uID = NU_TRAY_ICON_ID;
    data->uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP;
    data->uCallbackMessage = NU_WM_TRAY_CALLBACK;
    data->hIcon = LoadIconW(NULL, (LPCWSTR) IDI_APPLICATION);
    wcscpy(data->szTip, L"NaxUI desktop shell");
}

static int nui_dispatch_tray_command(int command) {
    int window_id = nui_focus_window_id();
    if (command == NU_DESKTOP_CMD_TRAY_SHOW) {
        if (window_id >= 0) return nu_desktop_tray_show(window_id);
        fprintf(stderr,
                "[NaxUI] Win32 tray show ignored: no NaxUI window exists\n");
        return 0;
    }
    if (command == NU_DESKTOP_CMD_TRAY_HIDE) {
        if (window_id >= 0) return nu_desktop_tray_hide(window_id);
        fprintf(stderr,
                "[NaxUI] Win32 tray hide ignored: no NaxUI window exists\n");
        return 0;
    }
    if (command == NU_DESKTOP_CMD_TRAY_QUIT) {
        return nu_desktop_tray_quit();
    }
    if (command >= NU_DESKTOP_CMD_BASE) {
        if (window_id >= 0) {
            event_push_desktop(window_id, command - NU_DESKTOP_CMD_BASE, 0);
            return 1;
        }
        fprintf(stderr,
                "[NaxUI] Win32 tray action ignored: no NaxUI window exists\n");
        return 0;
    }
    return 0;
}

static void nui_show_tray_menu(void) {
    POINT point;
    UINT command;
    HWND anchor;
    if (!g_tray_menu) return;
    GetCursorPos(&point);
    anchor = nui_focus_hwnd();
    if (!anchor) anchor = g_tray_hwnd;
    if (anchor) SetForegroundWindow(anchor);
    command = TrackPopupMenu(
        g_tray_menu,
        TPM_RETURNCMD | TPM_NONOTIFY | TPM_RIGHTBUTTON |
            TPM_LEFTALIGN | TPM_TOPALIGN,
        point.x, point.y, 0, anchor, NULL);
    if (command) (void) nui_dispatch_tray_command((int) command);
    if (anchor) PostMessageW(anchor, WM_NULL, 0, 0);
}

static LRESULT CALLBACK naxui_tray_wnd_proc(HWND hwnd, UINT message,
                                            WPARAM wparam, LPARAM lparam) {
    (void) hwnd;
    if (message == NU_WM_TRAY_CALLBACK) {
        UINT event = LOWORD(lparam);
        if (event == WM_LBUTTONUP || event == WM_RBUTTONUP ||
            event == WM_CONTEXTMENU || event == NIN_SELECT ||
            event == NIN_KEYSELECT) {
            nui_show_tray_menu();
        }
        return 0;
    }
    if (message == WM_COMMAND) {
        if (nui_dispatch_tray_command((int) LOWORD(wparam))) return 0;
    }
    return DefWindowProcW(hwnd, message, wparam, lparam);
}

static int nui_register_tray_window(HWND *out) {
    WNDCLASSEXW window_class;
    HINSTANCE instance;
    HWND hwnd;
    if (!g_tray_class_registered) {
        instance = GetModuleHandleW(NULL);
        memset(&window_class, 0, sizeof(window_class));
        window_class.cbSize = sizeof(window_class);
        window_class.lpfnWndProc = naxui_tray_wnd_proc;
        window_class.hInstance = instance;
        window_class.lpszClassName = L"NaxUITrayWindow";
        if (!RegisterClassExW(&window_class) &&
            GetLastError() != ERROR_CLASS_ALREADY_EXISTS) {
            snprintf(g_tray_blocker, sizeof(g_tray_blocker),
                     "Win32 tray callback window class registration failed "
                     "(GetLastError=%lu)",
                     (unsigned long) GetLastError());
            return 0;
        }
        g_tray_class_registered = 1;
    }
    hwnd = CreateWindowExW(0, L"NaxUITrayWindow", L"NaxUI Tray", 0,
                           0, 0, 0, 0, HWND_MESSAGE, NULL,
                           GetModuleHandleW(NULL), NULL);
    if (!hwnd) {
        snprintf(g_tray_blocker, sizeof(g_tray_blocker),
                 "Win32 tray requires a message-only callback window; "
                 "CreateWindowExW failed (GetLastError=%lu)",
                 (unsigned long) GetLastError());
        return 0;
    }
    *out = hwnd;
    return 1;
}

int nu_desktop_tray_supported(void) {
    return 1;
}

const char *nu_desktop_tray_blocker(void) {
    return g_tray_blocker;
}

int nu_desktop_tray_active(void) {
    return g_tray_icon_added ? 1 : 0;
}

int nu_desktop_clear_tray(void) {
    NOTIFYICONDATAW data;
    if (g_tray_icon_added && g_tray_hwnd) {
        nui_tray_notify_data(&data);
        Shell_NotifyIconW(NIM_DELETE, &data);
    }
    g_tray_icon_added = 0;
    if (g_tray_menu) {
        DestroyMenu(g_tray_menu);
        g_tray_menu = NULL;
    }
    if (g_tray_hwnd) {
        DestroyWindow(g_tray_hwnd);
        g_tray_hwnd = NULL;
    }
    return 1;
}

int nu_desktop_set_tray(const char *model) {
    NOTIFYICONDATAW data;
    HMENU menu;
    HWND hwnd = NULL;
    nu_desktop_clear_tray();
    g_tray_blocker[0] = 0;
    if (!nui_register_tray_window(&hwnd)) return 0;
    menu = CreatePopupMenu();
    if (!menu) {
        snprintf(g_tray_blocker, sizeof(g_tray_blocker),
                 "Win32 tray requires a popup HMENU; CreatePopupMenu failed");
        DestroyWindow(hwnd);
        return 0;
    }
    g_tray_hwnd = hwnd;
    if (!nui_append_menu_model(menu, model ? model : "")) {
        snprintf(g_tray_blocker, sizeof(g_tray_blocker),
                 "Win32 tray menu model is malformed");
        DestroyMenu(menu);
        DestroyWindow(hwnd);
        g_tray_hwnd = NULL;
        return 0;
    }
    AppendMenuW(menu, MF_SEPARATOR, 0, NULL);
    AppendMenuW(menu, MF_STRING, NU_DESKTOP_CMD_TRAY_SHOW,
                L"Show NaxUI Window");
    AppendMenuW(menu, MF_STRING, NU_DESKTOP_CMD_TRAY_HIDE,
                L"Hide NaxUI Window");
    AppendMenuW(menu, MF_SEPARATOR, 0, NULL);
    AppendMenuW(menu, MF_STRING, NU_DESKTOP_CMD_TRAY_QUIT, L"Quit NaxUI");
    g_tray_menu = menu;
    nui_tray_notify_data(&data);
    if (!Shell_NotifyIconW(NIM_ADD, &data)) {
        snprintf(g_tray_blocker, sizeof(g_tray_blocker),
                 "Shell_NotifyIconW(NIM_ADD) failed; Win32 tray needs "
                 "Explorer's notification area in the interactive session");
        nu_desktop_clear_tray();
        return 0;
    }
    g_tray_icon_added = 1;
    data.uVersion = NOTIFYICON_VERSION_4;
    (void) Shell_NotifyIconW(NIM_SETVERSION, &data);
    return 1;
}

int nu_desktop_tray_show(int id) {
    if (!nu_window_exists(id)) {
        fprintf(stderr,
                "[NaxUI] Win32 tray show failed: window id %d does not exist\n",
                id);
        return 0;
    }
    ShowWindow(g_windows[id].hwnd, SW_SHOW);
    return nu_window_focus(id);
}

int nu_desktop_tray_hide(int id) {
    if (!nu_window_exists(id)) {
        fprintf(stderr,
                "[NaxUI] Win32 tray hide failed: window id %d does not exist\n",
                id);
        return 0;
    }
    ShowWindow(g_windows[id].hwnd, SW_HIDE);
    return 1;
}

int nu_desktop_tray_focus(int id) {
    return nu_window_focus(id);
}

int nu_desktop_tray_quit(void) {
    event_push_quit();
    return 1;
}

int nu_desktop_deep_link_supported(void) {
    return 0;
}

const char *nu_desktop_deep_link_blocker(void) {
    return nu_desktop_blocker(NU_DESKTOP_SERVICE_DEEP_LINK);
}

const char *nu_desktop_take_deep_link(void) {
    return "";
}

int nu_desktop_recent_documents_supported(void) {
    return 0;
}

const char *nu_desktop_recent_documents_blocker(void) {
    return nu_desktop_blocker(NU_DESKTOP_SERVICE_RECENT_DOCUMENTS);
}

int nu_desktop_note_recent_document(const char *path) {
    (void) path;
    return 0;
}

const char *nu_desktop_recent_documents(void) {
    return "";
}

int nu_desktop_clear_recent_documents(void) {
    return 0;
}

int nu_desktop_start_at_login_supported(void) {
    return 0;
}

const char *nu_desktop_start_at_login_blocker(void) {
    return nu_desktop_blocker(NU_DESKTOP_SERVICE_START_AT_LOGIN);
}

int nu_desktop_start_at_login_enabled(void) {
    return 0;
}

int nu_desktop_set_start_at_login(int enabled) {
    (void) enabled;
    return 0;
}

int nu_desktop_single_instance_supported(void) {
    return 0;
}

const char *nu_desktop_single_instance_blocker(void) {
    return nu_desktop_blocker(NU_DESKTOP_SERVICE_SINGLE_INSTANCE);
}

int nu_desktop_single_instance_start(const char *identity) {
    (void) identity;
    return NU_DESKTOP_SINGLE_INSTANCE_ERROR;
}

const char *nu_desktop_single_instance_state(void) {
    return "";
}

int nu_desktop_single_instance_handoff(int kind, const char *value) {
    (void) kind;
    (void) value;
    return 0;
}

const char *nu_desktop_take_open_file(void) {
    return "";
}

const char *nu_desktop_open_file_error(void) {
    return "";
}

int nu_desktop_open_file_pending(void) {
    return 0;
}

const char *nu_desktop_take_activate(void) {
    return "";
}

int nu_desktop_activate_pending(void) {
    return 0;
}

int nu_desktop_set_quit_guard(int armed) {
    (void) armed;
    return 0;
}

int nu_desktop_quit_guard_armed(void) {
    return 0;
}

int nu_desktop_quit_request(void) {
    return 0;
}

int nu_desktop_quit_pending(void) {
    return 0;
}

int nu_desktop_quit_allow(void) {
    return 0;
}

int nu_desktop_quit_cancel_pending(void) {
    return 0;
}

int nu_desktop_relaunch(const char *arguments) {
    (void) arguments;
    return 0;
}

const char *nu_desktop_relaunch_blocker(void) {
    return nu_desktop_blocker(NU_DESKTOP_SERVICE_RELAUNCH);
}

int nu_desktop_dock_menu_supported(void) {
    return 0;
}

const char *nu_desktop_dock_menu_blocker(void) {
    return nu_desktop_blocker(NU_DESKTOP_SERVICE_DOCK_MENU);
}

static void event_push_preedit(int window_id) {
    event_push_redraw(window_id);
}

static void event_push_range_value(int window_id, const char *path, int value) {
    nu_event_t event;
    event_clear(&event);
    if (!path || !path[0]) return;
    snprintf(event.text, sizeof(event.text), "%s", path);
    event.code = 9;
    event.key = value;
    event_push(window_id, &event);
}

static void event_push_selection(int window_id, const char *path,
                                 int start, int end) {
    nu_event_t event;
    event_clear(&event);
    if (!path || !path[0]) return;
    snprintf(event.text, sizeof(event.text), "%s", path);
    event.code = 10;
    event.key = start;
    event.scroll = end;
    event_push(window_id, &event);
}

static void imm_load(void) {
    if (g_imm32_loaded) return;
    g_imm32_loaded = 1;
    g_imm32 = LoadLibraryW(L"imm32.dll");
    if (!g_imm32) {
        fprintf(stderr, "native: imm32.dll is unavailable; IME preedit is disabled\n");
        return;
    }
    g_imm_get_context = (HIMC (WINAPI *)(HWND))
        (void *) GetProcAddress(g_imm32, "ImmGetContext");
    g_imm_release_context = (BOOL (WINAPI *)(HWND, HIMC))
        (void *) GetProcAddress(g_imm32, "ImmReleaseContext");
    g_imm_get_composition_string = (LONG (WINAPI *)(HIMC, DWORD, LPVOID, DWORD))
        (void *) GetProcAddress(g_imm32, "ImmGetCompositionStringW");
    g_imm_set_candidate_window = (BOOL (WINAPI *)(HIMC, LPCANDIDATEFORM))
        (void *) GetProcAddress(g_imm32, "ImmSetCandidateWindow");
    g_imm_set_composition_window = (BOOL (WINAPI *)(HIMC, LPCOMPOSITIONFORM))
        (void *) GetProcAddress(g_imm32, "ImmSetCompositionWindow");
}

static void preedit_clear(void) {
    g_preedit_text[0] = 0;
    g_preedit_caret = 0;
    g_preedit_active = 0;
}

static void ime_update_spot(void) {
    HIMC context;
    POINT point;
    COMPOSITIONFORM composition;
    CANDIDATEFORM candidate;
    RECT client;
    imm_load();
    if (!g_hwnd || !g_ime_spot_valid || !g_imm_get_context ||
        !g_imm_release_context) return;
    context = g_imm_get_context(g_hwnd);
    if (!context) return;
    point.x = g_ime_spot_x;
    point.y = g_ime_spot_y;
    ClientToScreen(g_hwnd, &point);
    memset(&composition, 0, sizeof(composition));
    composition.dwStyle = CFS_POINT;
    composition.ptCurrentPos = point;
    if (GetClientRect(g_hwnd, &client)) {
        composition.rcArea.left = client.left;
        composition.rcArea.top = client.top;
        composition.rcArea.right = client.right;
        composition.rcArea.bottom = client.bottom;
        MapWindowPoints(g_hwnd, NULL, (POINT *) &composition.rcArea, 2);
    }
    memset(&candidate, 0, sizeof(candidate));
    candidate.dwIndex = 0;
    candidate.dwStyle = CFS_CANDIDATEPOS;
    candidate.ptCurrentPos = point;
    candidate.rcArea = composition.rcArea;
    if (g_imm_set_composition_window)
        g_imm_set_composition_window(context, &composition);
    if (g_imm_set_candidate_window)
        g_imm_set_candidate_window(context, &candidate);
    g_imm_release_context(g_hwnd, context);
}

static void ime_refresh_composition(HWND hwnd) {
    HIMC context;
    LONG bytes;
    LONG caret;
    wchar_t wide[1024];
    int chars;
    int caret_bytes;
    imm_load();
    if (!hwnd || !g_imm_get_context || !g_imm_release_context ||
        !g_imm_get_composition_string) {
        preedit_clear();
        return;
    }
    context = g_imm_get_context(hwnd);
    if (!context) {
        preedit_clear();
        return;
    }
    bytes = g_imm_get_composition_string(context, GCS_COMPSTR, NULL, 0);
    if (bytes <= 0 || bytes >= (LONG) (sizeof(wide) - sizeof(wchar_t))) {
        preedit_clear();
        g_imm_release_context(hwnd, context);
        return;
    }
    memset(wide, 0, sizeof(wide));
    if (g_imm_get_composition_string(context, GCS_COMPSTR, wide, (DWORD) bytes) < 0) {
        preedit_clear();
        g_imm_release_context(hwnd, context);
        return;
    }
    chars = (int) (bytes / (LONG) sizeof(wchar_t));
    wide[chars] = 0;
    caret = g_imm_get_composition_string(context, GCS_CURSORPOS, NULL, 0);
    if (caret < 0) caret = 0;
    if (caret > chars) caret = chars;
    WideCharToMultiByte(CP_UTF8, 0, wide, chars, g_preedit_text,
                        (int) sizeof(g_preedit_text) - 1, NULL, NULL);
    g_preedit_text[sizeof(g_preedit_text) - 1] = 0;
    caret_bytes = WideCharToMultiByte(CP_UTF8, 0, wide, (int) caret, NULL, 0, NULL, NULL);
    if (caret_bytes < 0) caret_bytes = 0;
    g_preedit_caret = caret_bytes;
    g_preedit_active = g_preedit_text[0] ? 1 : 0;
    g_imm_release_context(hwnd, context);
}

static void ime_handle_composition(HWND hwnd, LPARAM lparam) {
    HIMC context;
    wchar_t result[2048];
    LONG bytes;
    int chars;
    nu_win32_window_t *window = nui_window_for_hwnd(hwnd);
    int window_id = window ? window->id : nui_focus_window_id();
    imm_load();
    if (lparam & GCS_RESULTSTR) {
        context = g_imm_get_context ? g_imm_get_context(hwnd) : NULL;
        if (context && g_imm_get_composition_string) {
            memset(result, 0, sizeof(result));
            bytes = g_imm_get_composition_string(context, GCS_RESULTSTR, NULL, 0);
            if (bytes > 0 &&
                bytes < (LONG) (sizeof(result) - sizeof(wchar_t))) {
                if (g_imm_get_composition_string(
                        context, GCS_RESULTSTR, result, (DWORD) bytes) >= 0) {
                    chars = (int) (bytes / (LONG) sizeof(wchar_t));
                    result[chars] = 0;
                    if (chars > 0) {
                        event_push_text_w(window_id, result);
                        g_suppress_wm_chars = chars;
                        g_suppress_wm_chars_deadline = GetTickCount() + 100;
                    }
                }
            }
        }
        if (context && g_imm_release_context)
            g_imm_release_context(hwnd, context);
        preedit_clear();
        event_push_preedit(window_id);
    }
    if (lparam & GCS_COMPSTR) {
        ime_refresh_composition(hwnd);
        event_push_preedit(window_id);
    } else if (!(lparam & GCS_RESULTSTR)) {
        preedit_clear();
        event_push_preedit(window_id);
    }
}

static void test_hook_preedit(const unsigned char *data, DWORD size) {
    int caret;
    int window_id = nui_focus_window_id();
    DWORD text_length;
    if (!data || size < 4) return;
    memcpy(&caret, data, 4);
    text_length = size - 4;
    if (text_length >= sizeof(g_preedit_text)) text_length = sizeof(g_preedit_text) - 1;
    memcpy(g_preedit_text, data + 4, text_length);
    g_preedit_text[text_length] = 0;
    if (caret < 0) caret = 0;
    if (caret > (int) text_length) caret = (int) text_length;
    g_preedit_caret = caret;
    g_preedit_active = text_length > 0 ? 1 : 0;
    if (getenv("NAXUI_TRACE_IME")) {
        fprintf(stderr, "native: test hook preedit caret=%d bytes=%lu\n",
                g_preedit_caret, (unsigned long) text_length);
    }
    event_push_preedit(window_id);
}

static void test_hook_commit(const unsigned char *data, DWORD size) {
    wchar_t wide[2048];
    int chars;
    int window_id = nui_focus_window_id();
    if (!data || size == 0) return;
    chars = MultiByteToWideChar(CP_UTF8, 0, (const char *) data, (int) size,
                                wide, (int) (sizeof(wide) / sizeof(wide[0])) - 1);
    if (chars > 0) {
        wide[chars] = 0;
        event_push_text_w(window_id, wide);
        if (getenv("NAXUI_TRACE_IME")) {
            fprintf(stderr, "native: test hook commit bytes=%lu chars=%d\n",
                    (unsigned long) size, chars);
        }
    } else {
        if (getenv("NAXUI_TRACE_IME")) {
            fprintf(stderr, "native: test hook commit had no UTF-8 text (bytes=%lu)\n",
                    (unsigned long) size);
        }
    }
    preedit_clear();
    event_push_preedit(window_id);
}

static const char *backend_name(void) {
    if (g_backend_d3d) return g_d3d.hardware ? "windows-d3d11" : "windows-d3d11-warp";
    return "windows-win32-gdi";
}

const char *nu_win32_active_backend_name(void) {
    return backend_name();
}

static void update_backend_marker(void) {
    wchar_t marked[640];
    wchar_t backend_w[64];
    if (!g_hwnd) return;
    SetPropW(g_hwnd, L"NaxUIBackend", (HANDLE) backend_name());
    if (MultiByteToWideChar(CP_UTF8, 0, backend_name(), -1, backend_w,
                            (int) (sizeof(backend_w) / sizeof(backend_w[0]))) <= 0) {
        return;
    }
    wcscpy(marked, g_base_title);
    if (wcslen(marked) + wcslen(backend_w) + 4 >=
        sizeof(marked) / sizeof(marked[0])) {
        return;
    }
    wcscat(marked, L" [");
    wcscat(marked, backend_w);
    wcscat(marked, L"]");
    SetWindowTextW(g_hwnd, marked);
}

static void d3d_release(void) {
#define NU_RELEASE(ptr) do { if (ptr) { ptr->lpVtbl->Release(ptr); ptr = NULL; } } while (0)
    NU_RELEASE(g_d3d.target);
    NU_RELEASE(g_d3d.rasterizer);
    NU_RELEASE(g_d3d.sampler);
    NU_RELEASE(g_d3d.frame_view);
    NU_RELEASE(g_d3d.frame_texture);
    NU_RELEASE(g_d3d.pixel_shader);
    NU_RELEASE(g_d3d.vertex_shader);
    if (g_d3d.context) {
        g_d3d.context->lpVtbl->ClearState(g_d3d.context);
        NU_RELEASE(g_d3d.context);
    }
    NU_RELEASE(g_d3d.device);
    NU_RELEASE(g_d3d.swap);
#undef NU_RELEASE
    memset(&g_d3d, 0, sizeof(g_d3d));
}

static int d3d_create_frame_texture(int width, int height) {
    D3D11_TEXTURE2D_DESC desc;
    D3D11_SHADER_RESOURCE_VIEW_DESC view_desc;
    if (!g_d3d.device || width < 1 || height < 1) return 0;
    if (g_d3d.frame_view) {
        g_d3d.frame_view->lpVtbl->Release(g_d3d.frame_view);
        g_d3d.frame_view = NULL;
    }
    if (g_d3d.frame_texture) {
        g_d3d.frame_texture->lpVtbl->Release(g_d3d.frame_texture);
        g_d3d.frame_texture = NULL;
    }
    memset(&desc, 0, sizeof(desc));
    desc.Width = (UINT) width;
    desc.Height = (UINT) height;
    desc.MipLevels = 1;
    desc.ArraySize = 1;
    desc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
    desc.SampleDesc.Count = 1;
    desc.Usage = D3D11_USAGE_DYNAMIC;
    desc.BindFlags = D3D11_BIND_SHADER_RESOURCE;
    desc.CPUAccessFlags = D3D11_CPU_ACCESS_WRITE;
    if (FAILED(g_d3d.device->lpVtbl->CreateTexture2D(
            g_d3d.device, &desc, NULL, &g_d3d.frame_texture))) {
        fprintf(stderr, "native: D3D11 CreateTexture2D failed for %dx%d\n", width, height);
        return 0;
    }
    memset(&view_desc, 0, sizeof(view_desc));
    view_desc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
    view_desc.ViewDimension = D3D11_SRV_DIMENSION_TEXTURE2D;
    view_desc.Texture2D.MipLevels = 1;
    if (FAILED(g_d3d.device->lpVtbl->CreateShaderResourceView(
            g_d3d.device, (ID3D11Resource *) g_d3d.frame_texture,
            &view_desc, &g_d3d.frame_view))) {
        fprintf(stderr, "native: D3D11 CreateShaderResourceView failed\n");
        return 0;
    }
    g_d3d.width = width;
    g_d3d.height = height;
    return 1;
}

static int d3d_compile_shader(const char *name, const char *entry, const char *target,
                              ID3DBlob **blob) {
    HMODULE compiler;
    pD3DCompile compile;
    ID3DBlob *errors = NULL;
    HRESULT hr;
    static const char source[] =
        "struct VSOut { float4 pos : SV_POSITION; float2 uv : TEXCOORD0; };\n"
        "VSOut VS(uint id : SV_VertexID) {\n"
        "  VSOut o;\n"
        "  float2 p = float2((id & 1) ? 1.0 : -1.0, (id & 2) ? -1.0 : 1.0);\n"
        "  o.pos = float4(p, 0.0, 1.0);\n"
        "  o.uv = float2((p.x + 1.0) * 0.5, (1.0 - p.y) * 0.5);\n"
        "  return o;\n"
        "}\n"
        "Texture2D<float4> frame : register(t0);\n"
        "SamplerState sample_linear : register(s0);\n"
        "float4 PS(VSOut i) : SV_TARGET { return frame.Sample(sample_linear, i.uv); }\n";
    compiler = LoadLibraryW(L"d3dcompiler_47.dll");
    if (!compiler) compiler = LoadLibraryW(L"d3dcompiler_43.dll");
    if (!compiler) compiler = LoadLibraryW(L"d3dcompiler.dll");
    if (!compiler) {
        fprintf(stderr, "native: D3D11 shader compiler DLL is unavailable\n");
        return 0;
    }
    compile = (pD3DCompile) (void *) GetProcAddress(compiler, "D3DCompile");
    if (!compile) {
        fprintf(stderr, "native: D3DCompile export is unavailable\n");
        return 0;
    }
    hr = compile(source, sizeof(source) - 1, name, NULL, NULL, entry, target,
                 D3DCOMPILE_ENABLE_STRICTNESS, 0, blob, &errors);
    if (FAILED(hr)) {
        const char *message = errors ? (const char *) errors->lpVtbl->GetBufferPointer(errors)
                                     : "unknown compiler error";
        fprintf(stderr, "native: D3D11 shader %s failed (%ld): %s\n", entry,
                (long) hr, message ? message : "");
        if (errors) errors->lpVtbl->Release(errors);
        return 0;
    }
    if (errors) errors->lpVtbl->Release(errors);
    return 1;
}

static int d3d_create_pipeline(void) {
    ID3DBlob *vs_blob = NULL;
    ID3DBlob *ps_blob = NULL;
    D3D11_SAMPLER_DESC sampler;
    D3D11_RASTERIZER_DESC rasterizer;
    if (!d3d_compile_shader("naxui_frame", "VS", "vs_4_0", &vs_blob) ||
        !d3d_compile_shader("naxui_frame", "PS", "ps_4_0", &ps_blob)) {
        if (vs_blob) vs_blob->lpVtbl->Release(vs_blob);
        if (ps_blob) ps_blob->lpVtbl->Release(ps_blob);
        return 0;
    }
    if (FAILED(g_d3d.device->lpVtbl->CreateVertexShader(
            g_d3d.device, vs_blob->lpVtbl->GetBufferPointer(vs_blob),
            vs_blob->lpVtbl->GetBufferSize(vs_blob), NULL, &g_d3d.vertex_shader))) {
        fprintf(stderr, "native: D3D11 CreateVertexShader failed\n");
        vs_blob->lpVtbl->Release(vs_blob);
        ps_blob->lpVtbl->Release(ps_blob);
        return 0;
    }
    if (FAILED(g_d3d.device->lpVtbl->CreatePixelShader(
            g_d3d.device, ps_blob->lpVtbl->GetBufferPointer(ps_blob),
            ps_blob->lpVtbl->GetBufferSize(ps_blob), NULL, &g_d3d.pixel_shader))) {
        fprintf(stderr, "native: D3D11 CreatePixelShader failed\n");
        vs_blob->lpVtbl->Release(vs_blob);
        ps_blob->lpVtbl->Release(ps_blob);
        return 0;
    }
    vs_blob->lpVtbl->Release(vs_blob);
    ps_blob->lpVtbl->Release(ps_blob);

    memset(&sampler, 0, sizeof(sampler));
    sampler.Filter = D3D11_FILTER_MIN_MAG_MIP_POINT;
    sampler.AddressU = D3D11_TEXTURE_ADDRESS_CLAMP;
    sampler.AddressV = D3D11_TEXTURE_ADDRESS_CLAMP;
    sampler.AddressW = D3D11_TEXTURE_ADDRESS_CLAMP;
    sampler.ComparisonFunc = D3D11_COMPARISON_NEVER;
    sampler.MaxLOD = D3D11_FLOAT32_MAX;
    if (FAILED(g_d3d.device->lpVtbl->CreateSamplerState(
            g_d3d.device, &sampler, &g_d3d.sampler))) {
        fprintf(stderr, "native: D3D11 CreateSamplerState failed\n");
        return 0;
    }
    memset(&rasterizer, 0, sizeof(rasterizer));
    rasterizer.FillMode = D3D11_FILL_SOLID;
    rasterizer.CullMode = D3D11_CULL_NONE;
    rasterizer.DepthClipEnable = TRUE;
    if (FAILED(g_d3d.device->lpVtbl->CreateRasterizerState(
            g_d3d.device, &rasterizer, &g_d3d.rasterizer))) {
        fprintf(stderr, "native: D3D11 CreateRasterizerState failed\n");
        return 0;
    }
    return 1;
}

static int d3d_make_target(void) {
    ID3D11Texture2D *buffer = NULL;
    if (g_d3d.target) {
        g_d3d.target->lpVtbl->Release(g_d3d.target);
        g_d3d.target = NULL;
    }
    if (!g_d3d.swap || !g_d3d.device) return 0;
    if (FAILED(g_d3d.swap->lpVtbl->GetBuffer(
            g_d3d.swap, 0, &NU_IID_ID3D11Texture2D, (void **) &buffer))) {
        fprintf(stderr, "native: D3D11 swap-chain GetBuffer failed\n");
        return 0;
    }
    if (FAILED(g_d3d.device->lpVtbl->CreateRenderTargetView(
            g_d3d.device, (ID3D11Resource *) buffer, NULL, &g_d3d.target))) {
        fprintf(stderr, "native: D3D11 CreateRenderTargetView failed\n");
        buffer->lpVtbl->Release(buffer);
        return 0;
    }
    buffer->lpVtbl->Release(buffer);
    return 1;
}

// Create a DXGI swap chain for the window.  The flip-model path is preferred:
// on some Windows hosts (remote/indirect display drivers) the legacy bitblt
// swap effect reports DXGI_STATUS_OCCLUDED for every Present and never shows a
// frame, while the flip model composites normally.
static int d3d_create_swap(HWND hwnd, int width, int height, int flip) {
    IDXGIDevice *dxgi_device = NULL;
    IDXGIAdapter *adapter = NULL;
    IDXGIFactory2 *factory = NULL;
    IDXGISwapChain1 *swap1 = NULL;
    DXGI_SWAP_CHAIN_DESC1 desc;
    HRESULT hr;
    int ok = 0;
    if (!g_d3d.device) return 0;
    if (FAILED(g_d3d.device->lpVtbl->QueryInterface(
            g_d3d.device, &IID_IDXGIDevice, (void **) &dxgi_device))) {
        fprintf(stderr, "native: D3D11 IDXGIDevice query failed\n");
        return 0;
    }
    if (FAILED(dxgi_device->lpVtbl->GetAdapter(dxgi_device, &adapter))) {
        fprintf(stderr, "native: DXGI adapter query failed\n");
        dxgi_device->lpVtbl->Release(dxgi_device);
        return 0;
    }
    if (FAILED(adapter->lpVtbl->GetParent(
            adapter, &IID_IDXGIFactory2, (void **) &factory))) {
        fprintf(stderr, "native: IDXGIFactory2 is unavailable on this host\n");
        adapter->lpVtbl->Release(adapter);
        dxgi_device->lpVtbl->Release(dxgi_device);
        return 0;
    }
    memset(&desc, 0, sizeof(desc));
    desc.Width = (UINT) width;
    desc.Height = (UINT) height;
    desc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
    desc.SampleDesc.Count = 1;
    desc.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
    desc.BufferCount = 2;
    desc.Scaling = DXGI_SCALING_STRETCH;
    desc.SwapEffect = flip ? DXGI_SWAP_EFFECT_FLIP_DISCARD : DXGI_SWAP_EFFECT_DISCARD;
    desc.AlphaMode = DXGI_ALPHA_MODE_IGNORE;
    desc.Flags = 0;
    hr = factory->lpVtbl->CreateSwapChainForHwnd(
            factory, (IUnknown *) g_d3d.device, hwnd, &desc, NULL, NULL, &swap1);
    if (SUCCEEDED(hr) && swap1) {
        g_d3d.swap = (IDXGISwapChain *) swap1;
        g_d3d.flip = flip;
        ok = 1;
    } else {
        fprintf(stderr, "native: DXGI %s swap-chain creation failed (hr=0x%08lx)\n",
                flip ? "flip-model" : "bitblt", (unsigned long) hr);
    }
    factory->lpVtbl->Release(factory);
    adapter->lpVtbl->Release(adapter);
    dxgi_device->lpVtbl->Release(dxgi_device);
    return ok;
}

static int d3d_init(HWND hwnd, int width, int height) {
    HMODULE d3d11;
    PFN_D3D11_CREATE_DEVICE create;
    D3D_FEATURE_LEVEL levels[3];
    D3D_FEATURE_LEVEL obtained;
    D3D_DRIVER_TYPE drivers[2];
    HRESULT hr;
    int i;
    if (!hwnd || width < 1 || height < 1) return 0;
    d3d_release();
    if (g_test_hooks && getenv("NAXUI_D3D_FAIL_INIT")) {
        fprintf(stderr, "native: D3D11 init failure injected by NAXUI_D3D_FAIL_INIT\n");
        return 0;
    }
    d3d11 = LoadLibraryW(L"d3d11.dll");
    if (!d3d11) {
        fprintf(stderr, "native: d3d11.dll is unavailable\n");
        return 0;
    }
    create = (PFN_D3D11_CREATE_DEVICE) (void *) GetProcAddress(d3d11, "D3D11CreateDevice");
    if (!create) {
        fprintf(stderr, "native: D3D11CreateDevice export is unavailable\n");
        FreeLibrary(d3d11);
        return 0;
    }
    levels[0] = D3D_FEATURE_LEVEL_11_0;
    levels[1] = D3D_FEATURE_LEVEL_10_1;
    levels[2] = D3D_FEATURE_LEVEL_10_0;
    drivers[0] = D3D_DRIVER_TYPE_HARDWARE;
    drivers[1] = D3D_DRIVER_TYPE_WARP;
    hr = E_FAIL;
    for (i = 0; i < 2; i++) {
        hr = create(NULL, drivers[i], NULL, 0, levels, 3, D3D11_SDK_VERSION,
                    &g_d3d.device, &obtained, &g_d3d.context);
        if (SUCCEEDED(hr)) break;
        fprintf(stderr, "native: D3D11CreateDevice %s failed (hr=0x%08lx)\n",
                i == 0 ? "hardware" : "WARP", (unsigned long) hr);
        d3d_release();
    }
    if (FAILED(hr)) {
        FreeLibrary(d3d11);
        fprintf(stderr, "native: D3D11 device creation failed; GDI/DIB fallback remains available\n");
        return 0;
    }
    // Keep d3d11.dll loaded for the lifetime of the device; the runtime does
    // not take its own module reference for the device objects it hands back.
    g_d3d.hardware = (i == 0) ? 1 : 0;
    if (!d3d_create_swap(hwnd, width, height, 1)) {
        fprintf(stderr, "native: D3D11 flip-model swap chain unavailable; trying the legacy bitblt swap chain\n");
        if (!d3d_create_swap(hwnd, width, height, 0)) {
            fprintf(stderr, "native: DXGI swap-chain creation failed; closing the D3D11 path\n");
            d3d_release();
            FreeLibrary(d3d11);
            return 0;
        }
    }
    if (!d3d_create_pipeline() || !d3d_make_target() ||
        !d3d_create_frame_texture(width, height)) {
        fprintf(stderr, "native: D3D11 pipeline setup failed; closing the D3D11 path\n");
        d3d_release();
        FreeLibrary(d3d11);
        return 0;
    }
    g_d3d.ready = 1;
    fprintf(stderr, "native: D3D11 %s device active (%s, %s swap chain)\n",
            g_d3d.hardware ? "hardware" : "WARP",
            g_d3d.hardware ? "windows-d3d11" : "windows-d3d11-warp",
            g_d3d.flip ? "flip-model" : "bitblt");
    return 1;
}

static int d3d_resize_buffers(int width, int height) {
    if (!g_d3d.ready || !g_d3d.swap) return 0;
    if (width < 1 || height < 1) return 0;
    if (width == g_d3d.width && height == g_d3d.height) return 1;
    if (g_d3d.target) {
        g_d3d.target->lpVtbl->Release(g_d3d.target);
        g_d3d.target = NULL;
    }
    if (g_d3d.context) g_d3d.context->lpVtbl->OMSetRenderTargets(g_d3d.context, 0, NULL, NULL);
    if (FAILED(g_d3d.swap->lpVtbl->ResizeBuffers(
            g_d3d.swap, 0, (UINT) width, (UINT) height,
            DXGI_FORMAT_UNKNOWN, 0))) {
        fprintf(stderr, "native: D3D11 ResizeBuffers failed for %dx%d\n", width, height);
        return 0;
    }
    if (!d3d_make_target() || !d3d_create_frame_texture(width, height)) return 0;
    return 1;
}

static int d3d_present(int width, int height) {
    D3D11_MAPPED_SUBRESOURCE mapped;
    D3D11_VIEWPORT viewport;
    FLOAT clear_color[4];
    HRESULT hr;
    int row;
    int copy_w;
    int copy_h;
    if (!g_d3d.ready || !g_d3d.swap || !g_d3d.context || !g_d3d.target ||
        !g_back.bits || !g_d3d.frame_texture) return 0;
    if (!d3d_resize_buffers(width, height)) return 0;
    copy_w = g_back.width < width ? g_back.width : width;
    copy_h = g_back.height < height ? g_back.height : height;
    if (copy_w < 1 || copy_h < 1) return 0;
    memset(&mapped, 0, sizeof(mapped));
    hr = g_d3d.context->lpVtbl->Map(
            g_d3d.context, (ID3D11Resource *) g_d3d.frame_texture, 0,
            D3D11_MAP_WRITE_DISCARD, 0, &mapped);
    if (FAILED(hr)) {
        fprintf(stderr, "native: D3D11 frame texture Map failed (hr=0x%08lx)\n",
                (unsigned long) hr);
        return 0;
    }
    for (row = 0; row < copy_h; row++) {
        const uint8_t *src = (const uint8_t *) g_back.bits +
                             (size_t) row * (size_t) g_back.width * 4U;
        uint8_t *dst = (uint8_t *) mapped.pData + (size_t) row * mapped.RowPitch;
        memcpy(dst, src, (size_t) copy_w * 4U);
    }
    g_d3d.context->lpVtbl->Unmap(
            g_d3d.context, (ID3D11Resource *) g_d3d.frame_texture, 0);

    viewport.TopLeftX = 0.0f;
    viewport.TopLeftY = 0.0f;
    viewport.Width = (float) width;
    viewport.Height = (float) height;
    viewport.MinDepth = 0.0f;
    viewport.MaxDepth = 1.0f;
    g_d3d.context->lpVtbl->OMSetRenderTargets(g_d3d.context, 1, &g_d3d.target, NULL);
    g_d3d.context->lpVtbl->RSSetViewports(g_d3d.context, 1, &viewport);
    clear_color[0] = 0.0f;
    clear_color[1] = 0.0f;
    clear_color[2] = 0.0f;
    clear_color[3] = 1.0f;
    g_d3d.context->lpVtbl->ClearRenderTargetView(
            g_d3d.context, g_d3d.target, clear_color);
    g_d3d.context->lpVtbl->IASetInputLayout(g_d3d.context, NULL);
    g_d3d.context->lpVtbl->IASetPrimitiveTopology(
            g_d3d.context, D3D11_PRIMITIVE_TOPOLOGY_TRIANGLESTRIP);
    g_d3d.context->lpVtbl->VSSetShader(g_d3d.context, g_d3d.vertex_shader, NULL, 0);
    g_d3d.context->lpVtbl->PSSetShader(g_d3d.context, g_d3d.pixel_shader, NULL, 0);
    g_d3d.context->lpVtbl->PSSetShaderResources(
            g_d3d.context, 0, 1, &g_d3d.frame_view);
    g_d3d.context->lpVtbl->PSSetSamplers(g_d3d.context, 0, 1, &g_d3d.sampler);
    g_d3d.context->lpVtbl->RSSetState(g_d3d.context, g_d3d.rasterizer);
    g_d3d.context->lpVtbl->Draw(g_d3d.context, 4, 0);
    hr = g_d3d.swap->lpVtbl->Present(g_d3d.swap, 1, 0);
    if (hr == DXGI_STATUS_OCCLUDED) {
        if (!g_d3d.occluded) {
            fprintf(stderr,
                    "native: D3D11 swap chain reports DXGI_STATUS_OCCLUDED; presentation is paused until the window is visible again\n");
            g_d3d.occluded = 1;
        }
        // A flip-model swap chain legitimately reports occlusion while the
        // window is hidden or minimized; keep the GPU backend.  The legacy
        // bitblt swap effect can be stuck occluded on some hosts, which is a
        // real presentation failure because nothing reaches the window.
        if (g_d3d.flip) return 1;
        fprintf(stderr,
                "native: D3D11 bitblt presentation never reached the window; dropping the GPU backend\n");
        return 0;
    }
    g_d3d.occluded = 0;
    if (FAILED(hr)) {
        fprintf(stderr, "native: D3D11 Present failed (hr=0x%08lx)\n",
                (unsigned long) hr);
        return 0;
    }
    return 1;
}

static char *dup_string(const char *text) {
    size_t length;
    char *copy;
    if (!text) text = "";
    length = strlen(text);
    copy = (char *) malloc(length + 1U);
    if (!copy) return NULL;
    memcpy(copy, text, length + 1U);
    return copy;
}

static void a11y_node_free(nu_a11y_node_t *node) {
    int i;
    if (!node) return;
    free(node->path);
    free(node->role);
    free(node->label);
    free(node->hint);
    free(node->value);
    for (i = 0; i < node->child_count; i++)
        a11y_node_free(&node->children[i]);
    free(node->children);
    memset(node, 0, sizeof(*node));
}

static void json_skip_ws(const char **cursor) {
    while (**cursor == ' ' || **cursor == '\t' || **cursor == '\r' || **cursor == '\n')
        (*cursor)++;
}

static char *json_parse_string(const char **cursor) {
    const char *p;
    char *out;
    char *write;
    size_t capacity;
    if (!cursor || **cursor != '"') return NULL;
    p = *cursor + 1;
    capacity = strlen(p) + 1U;
    out = (char *) malloc(capacity);
    if (!out) return NULL;
    write = out;
    while (*p && *p != '"') {
        if (*p == '\\') {
            p++;
            switch (*p) {
                case '"': *write++ = '"'; break;
                case '\\': *write++ = '\\'; break;
                case '/': *write++ = '/'; break;
                case 'n': *write++ = '\n'; break;
                case 'r': *write++ = '\r'; break;
                case 't': *write++ = '\t'; break;
                default:
                    free(out);
                    return NULL;
            }
            if (*p) p++;
        } else {
            *write++ = *p++;
        }
    }
    if (*p != '"') {
        free(out);
        return NULL;
    }
    *write = 0;
    *cursor = p + 1;
    return out;
}

static int json_parse_bool(const char **cursor, int *out) {
    if (strncmp(*cursor, "true", 4) == 0) {
        *cursor += 4;
        *out = 1;
        return 1;
    }
    if (strncmp(*cursor, "false", 5) == 0) {
        *cursor += 5;
        *out = 0;
        return 1;
    }
    return 0;
}

static int json_parse_int(const char **cursor, int *out) {
    char *end = NULL;
    long value;
    if (!cursor || !*cursor || !out) return 0;
    value = strtol(*cursor, &end, 10);
    if (end == *cursor) return 0;
    *out = (int) value;
    *cursor = end;
    return 1;
}

static void json_skip_value(const char **cursor) {
    int depth = 0;
    int in_string = 0;
    char escaped = 0;
    if (**cursor == '"') {
        const char *p = *cursor;
        json_parse_string(&p);
        *cursor = p;
        return;
    }
    do {
        char ch = **cursor;
        if (!ch) return;
        if (in_string) {
            if (escaped) {
                escaped = 0;
            } else if (ch == '\\') {
                escaped = 1;
            } else if (ch == '"') {
                in_string = 0;
            }
        } else if (ch == '"') {
            in_string = 1;
        } else if (ch == '[' || ch == '{') {
            depth++;
        } else if (ch == ']' || ch == '}') {
            if (depth == 0) return;
            depth--;
            if (depth == 0) {
                (*cursor)++;
                return;
            }
        } else if (ch == ',' && depth == 0) {
            return;
        }
        (*cursor)++;
    } while (depth > 0 || in_string || (**cursor != ',' && **cursor != '}'));
}

static int json_parse_node(const char **cursor, nu_a11y_node_t *node);

static int json_parse_children(const char **cursor, nu_a11y_node_t *node) {
    nu_a11y_node_t child;
    nu_a11y_node_t *grown;
    if (**cursor != '[') return 0;
    (*cursor)++;
    json_skip_ws(cursor);
    if (**cursor == ']') {
        (*cursor)++;
        return 1;
    }
    for (;;) {
        memset(&child, 0, sizeof(child));
        json_skip_ws(cursor);
        if (!json_parse_node(cursor, &child)) return 0;
        grown = (nu_a11y_node_t *) realloc(
            node->children, (size_t) (node->child_count + 1) * sizeof(nu_a11y_node_t));
        if (!grown) {
            a11y_node_free(&child);
            return 0;
        }
        node->children = grown;
        node->children[node->child_count] = child;
        node->child_count++;
        json_skip_ws(cursor);
        if (**cursor == ',') {
            (*cursor)++;
            continue;
        }
        if (**cursor == ']') {
            (*cursor)++;
            return 1;
        }
        return 0;
    }
}

static int json_parse_node(const char **cursor, nu_a11y_node_t *node) {
    char *key;
    memset(node, 0, sizeof(*node));
    json_skip_ws(cursor);
    if (**cursor != '{') return 0;
    (*cursor)++;
    for (;;) {
        json_skip_ws(cursor);
        if (**cursor == '}') {
            (*cursor)++;
            return 1;
        }
        key = json_parse_string(cursor);
        if (!key) return 0;
        json_skip_ws(cursor);
        if (**cursor != ':') {
            free(key);
            return 0;
        }
        (*cursor)++;
        json_skip_ws(cursor);
        if (strcmp(key, "path") == 0) {
            node->path = json_parse_string(cursor);
        } else if (strcmp(key, "role") == 0) {
            node->role = json_parse_string(cursor);
        } else if (strcmp(key, "label") == 0) {
            node->label = json_parse_string(cursor);
        } else if (strcmp(key, "hint") == 0) {
            node->hint = json_parse_string(cursor);
        } else if (strcmp(key, "value") == 0) {
            node->value = json_parse_string(cursor);
        } else if (strcmp(key, "checked") == 0) {
            json_parse_bool(cursor, &node->checked);
        } else if (strcmp(key, "expanded") == 0) {
            json_parse_bool(cursor, &node->expanded);
        } else if (strcmp(key, "selected") == 0) {
            json_parse_bool(cursor, &node->selected);
        } else if (strcmp(key, "rangeValue") == 0) {
            json_parse_bool(cursor, &node->range_value);
        } else if (strcmp(key, "min") == 0) {
            json_parse_int(cursor, &node->min);
        } else if (strcmp(key, "max") == 0) {
            json_parse_int(cursor, &node->max);
        } else if (strcmp(key, "x") == 0) {
            json_parse_int(cursor, &node->x);
        } else if (strcmp(key, "y") == 0) {
            json_parse_int(cursor, &node->y);
        } else if (strcmp(key, "w") == 0) {
            json_parse_int(cursor, &node->w);
        } else if (strcmp(key, "h") == 0) {
            json_parse_int(cursor, &node->h);
        } else if (strcmp(key, "actionable") == 0) {
            json_parse_bool(cursor, &node->actionable);
        } else if (strcmp(key, "enabled") == 0) {
            json_parse_bool(cursor, &node->enabled);
        } else if (strcmp(key, "children") == 0) {
            json_parse_children(cursor, node);
        } else {
            json_skip_value(cursor);
        }
        free(key);
        json_skip_ws(cursor);
        if (**cursor == ',') {
            (*cursor)++;
            continue;
        }
        if (**cursor == '}') {
            (*cursor)++;
            return 1;
        }
        return 0;
    }
}

static int a11y_node_clone(nu_a11y_node_t *dst, const nu_a11y_node_t *src) {
    int i;
    memset(dst, 0, sizeof(*dst));
    dst->path = dup_string(src->path);
    dst->role = dup_string(src->role);
    dst->label = dup_string(src->label);
    dst->hint = dup_string(src->hint);
    dst->value = dup_string(src->value);
    dst->checked = src->checked;
    dst->expanded = src->expanded;
    dst->selected = src->selected;
    dst->range_value = src->range_value;
    dst->min = src->min;
    dst->max = src->max;
    dst->x = src->x;
    dst->y = src->y;
    dst->w = src->w;
    dst->h = src->h;
    dst->actionable = src->actionable;
    dst->enabled = src->enabled;
    if (src->child_count > 0) {
        dst->children = (nu_a11y_node_t *) calloc(
            (size_t) src->child_count, sizeof(nu_a11y_node_t));
        if (!dst->children) return 0;
        dst->child_count = src->child_count;
        for (i = 0; i < src->child_count; i++) {
            if (!a11y_node_clone(&dst->children[i], &src->children[i])) return 0;
        }
    }
    return 1;
}

static void a11y_parse_tree(void) {
    const char *cursor;
    nu_a11y_node_t parsed;
    AcquireSRWLockExclusive(&g_a11y_lock);
    a11y_node_free(&g_a11y_prev_tree);
    g_a11y_prev_tree = g_a11y_tree;
    g_a11y_prev_valid = g_a11y_tree_valid;
    memset(&g_a11y_tree, 0, sizeof(g_a11y_tree));
    g_a11y_tree_valid = 0;
    memset(&parsed, 0, sizeof(parsed));
    cursor = g_a11y_json;
    json_skip_ws(&cursor);
    if (*cursor == '{' && json_parse_node(&cursor, &parsed)) {
        g_a11y_tree = parsed;
        g_a11y_tree_valid = 1;
    } else {
        a11y_node_free(&parsed);
    }
    ReleaseSRWLockExclusive(&g_a11y_lock);
}

static void acc_load_modules(void) {
    if (g_acc_modules_loaded) return;
    g_acc_modules_loaded = 1;
    g_oleacc = LoadLibraryW(L"oleacc.dll");
    g_oleaut32 = LoadLibraryW(L"oleaut32.dll");
    if (g_oleacc) {
        g_lresult_from_object = (LRESULT (WINAPI *)(REFIID, WPARAM, IUnknown *))
            (void *) GetProcAddress(g_oleacc, "LresultFromObject");
    }
    if (g_oleaut32) {
        g_sys_alloc_string = (BSTR (WINAPI *)(const OLECHAR *))
            (void *) GetProcAddress(g_oleaut32, "SysAllocString");
        g_sys_free_string = (void (WINAPI *)(BSTR))
            (void *) GetProcAddress(g_oleaut32, "SysFreeString");
    }
}

static const GUID NU_IID_IUnknown =
    {0x00000000, 0x0000, 0x0000, {0xc0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46}};
static const GUID NU_IID_IDispatch =
    {0x00020400, 0x0000, 0x0000, {0xc0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46}};
static const GUID NU_IID_IAccessible =
    {0x618736e0, 0x3c3d, 0x11cf, {0x81, 0x0c, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71}};

static IAccessibleVtbl g_acc_vtbl;

static BSTR utf8_bstr(const char *text) {
    wchar_t wide[4096];
    int length;
    acc_load_modules();
    if (!g_sys_alloc_string || !text) return NULL;
    length = utf8_to_utf16(text, wide, 4096);
    if (length < 0) return NULL;
    return g_sys_alloc_string(wide);
}

static LONG acc_role_for(const char *role) {
    if (!role) return ROLE_SYSTEM_GROUPING;
    if (strcmp(role, "button") == 0) return ROLE_SYSTEM_PUSHBUTTON;
    if (strcmp(role, "checkbox") == 0) return ROLE_SYSTEM_CHECKBUTTON;
    if (strcmp(role, "radio") == 0) return ROLE_SYSTEM_RADIOBUTTON;
    if (strcmp(role, "radiogroup") == 0) return ROLE_SYSTEM_GROUPING;
    if (strcmp(role, "switch") == 0) return ROLE_SYSTEM_CHECKBUTTON;
    if (strcmp(role, "slider") == 0) return ROLE_SYSTEM_SLIDER;
    if (strcmp(role, "combobox") == 0) return ROLE_SYSTEM_COMBOBOX;
    if (strcmp(role, "tree") == 0) return ROLE_SYSTEM_OUTLINE;
    if (strcmp(role, "treeitem") == 0) return ROLE_SYSTEM_OUTLINEITEM;
    if (strcmp(role, "textbox") == 0 || strcmp(role, "input") == 0)
        return ROLE_SYSTEM_TEXT;
    if (strcmp(role, "text") == 0) return ROLE_SYSTEM_STATICTEXT;
    if (strcmp(role, "progressbar") == 0) return ROLE_SYSTEM_PROGRESSBAR;
    if (strcmp(role, "separator") == 0) return ROLE_SYSTEM_SEPARATOR;
    if (strcmp(role, "list") == 0) return ROLE_SYSTEM_LIST;
    if (strcmp(role, "grid") == 0) return ROLE_SYSTEM_TABLE;
    if (strcmp(role, "status") == 0) return ROLE_SYSTEM_STATICTEXT;
    if (strcmp(role, "presentation") == 0) return ROLE_SYSTEM_STATICTEXT;
    return ROLE_SYSTEM_GROUPING;
}

static nu_a11y_node_t *acc_node_for_id(nu_acc_t *self, VARIANT var_id) {
    int id;
    if (!self || !self->node) return NULL;
    if (var_id.vt == VT_I2) id = (int) var_id.iVal;
    else if (var_id.vt == VT_I4) id = (int) var_id.lVal;
    else id = 0;
    if (id == CHILDID_SELF) return self->node;
    if (id > 0 && id <= self->node->child_count)
        return &self->node->children[id - 1];
    return NULL;
}

static nu_acc_t *acc_create_clone(const nu_a11y_node_t *source, nu_acc_t *parent) {
    nu_acc_t *object = (nu_acc_t *) calloc(1, sizeof(nu_acc_t));
    if (!object) return NULL;
    object->acc.lpVtbl = &g_acc_vtbl;
    object->refs = 1;
    object->owns_node = 1;
    object->node = (nu_a11y_node_t *) calloc(1, sizeof(nu_a11y_node_t));
    if (!object->node || !a11y_node_clone(object->node, source)) {
        free(object->node);
        free(object);
        return NULL;
    }
    object->parent = parent;
    if (parent) InterlockedIncrement(&parent->refs);
    return object;
}

static HRESULT STDMETHODCALLTYPE acc_QueryInterface(
        IAccessible *This, REFIID riid, void **object) {
    nu_acc_t *self = (nu_acc_t *) This;
    if (!object) return E_POINTER;
    if (IsEqualGUID(riid, &NU_IID_IUnknown) ||
        IsEqualGUID(riid, &NU_IID_IDispatch) ||
        IsEqualGUID(riid, &NU_IID_IAccessible)) {
        InterlockedIncrement(&self->refs);
        *object = self;
        return S_OK;
    }
    *object = NULL;
    return E_NOINTERFACE;
}

static ULONG STDMETHODCALLTYPE acc_AddRef(IAccessible *This) {
    return (ULONG) InterlockedIncrement(&((nu_acc_t *) This)->refs);
}

static ULONG STDMETHODCALLTYPE acc_Release(IAccessible *This) {
    nu_acc_t *self = (nu_acc_t *) This;
    LONG refs = InterlockedDecrement(&self->refs);
    if (refs == 0 && !self->is_root) {
        if (self->owns_node && self->node) {
            a11y_node_free(self->node);
            free(self->node);
        }
        if (self->parent) acc_Release(&self->parent->acc);
        free(self);
    }
    return (ULONG) refs;
}

static HRESULT STDMETHODCALLTYPE acc_GetTypeInfoCount(IAccessible *This, UINT *count) {
    (void) This;
    if (count) *count = 0;
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE acc_GetTypeInfo(
        IAccessible *This, UINT info, LCID lcid, ITypeInfo **type_info) {
    (void) This; (void) info; (void) lcid;
    if (type_info) *type_info = NULL;
    return E_NOTIMPL;
}

static HRESULT STDMETHODCALLTYPE acc_GetIDsOfNames(
        IAccessible *This, REFIID riid, LPOLESTR *names, UINT count,
        LCID lcid, DISPID *ids) {
    (void) This; (void) riid; (void) names; (void) count; (void) lcid; (void) ids;
    return E_NOTIMPL;
}

static HRESULT STDMETHODCALLTYPE acc_Invoke(
        IAccessible *This, DISPID member, REFIID riid, LCID lcid, WORD flags,
        DISPPARAMS *params, VARIANT *result, EXCEPINFO *exception, UINT *arg_error) {
    (void) This; (void) member; (void) riid; (void) lcid; (void) flags;
    (void) params; (void) result; (void) exception; (void) arg_error;
    return E_NOTIMPL;
}

static HRESULT STDMETHODCALLTYPE acc_getParent(IAccessible *This, IDispatch **parent) {
    nu_acc_t *self = (nu_acc_t *) This;
    if (!parent) return E_POINTER;
    if (!self->parent) {
        *parent = NULL;
        return S_FALSE;
    }
    InterlockedIncrement(&self->parent->refs);
    *parent = (IDispatch *) &self->parent->acc;
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE acc_getChildCount(IAccessible *This, LONG *count) {
    nu_acc_t *self = (nu_acc_t *) This;
    if (!count) return E_POINTER;
    *count = self->node ? self->node->child_count : 0;
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE acc_getChild(
        IAccessible *This, VARIANT var_id, IDispatch **child) {
    nu_acc_t *self = (nu_acc_t *) This;
    nu_a11y_node_t *node;
    nu_acc_t *object;
    if (!child) return E_POINTER;
    *child = NULL;
    node = acc_node_for_id(self, var_id);
    if (!node || node == self->node) return S_FALSE;
    object = acc_create_clone(node, self);
    if (!object) return E_OUTOFMEMORY;
    *child = (IDispatch *) &object->acc;
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE acc_getName(
        IAccessible *This, VARIANT var_id, BSTR *name) {
    nu_acc_t *self = (nu_acc_t *) This;
    nu_a11y_node_t *node = acc_node_for_id(self, var_id);
    if (!name) return E_POINTER;
    *name = NULL;
    if (!node) return E_INVALIDARG;
    *name = utf8_bstr(node->label ? node->label : node->role);
    return *name ? S_OK : S_FALSE;
}

static HRESULT STDMETHODCALLTYPE acc_getValue(
        IAccessible *This, VARIANT var_id, BSTR *value) {
    nu_acc_t *self = (nu_acc_t *) This;
    nu_a11y_node_t *node = acc_node_for_id(self, var_id);
    if (!value) return E_POINTER;
    *value = NULL;
    if (!node || !node->value || !node->value[0]) return S_FALSE;
    *value = utf8_bstr(node->value);
    return *value ? S_OK : S_FALSE;
}

static HRESULT STDMETHODCALLTYPE acc_getDescription(
        IAccessible *This, VARIANT var_id, BSTR *description) {
    nu_acc_t *self = (nu_acc_t *) This;
    nu_a11y_node_t *node = acc_node_for_id(self, var_id);
    if (!description) return E_POINTER;
    *description = NULL;
    if (!node || !node->hint || !node->hint[0]) return S_FALSE;
    *description = utf8_bstr(node->hint);
    return *description ? S_OK : S_FALSE;
}

static HRESULT STDMETHODCALLTYPE acc_getRole(
        IAccessible *This, VARIANT var_id, VARIANT *role) {
    nu_acc_t *self = (nu_acc_t *) This;
    nu_a11y_node_t *node = acc_node_for_id(self, var_id);
    if (!role) return E_POINTER;
    role->vt = VT_I4;
    role->lVal = node ? acc_role_for(node->role) : ROLE_SYSTEM_GROUPING;
    return node ? S_OK : E_INVALIDARG;
}

static HRESULT STDMETHODCALLTYPE acc_getState(
        IAccessible *This, VARIANT var_id, VARIANT *state) {
    nu_acc_t *self = (nu_acc_t *) This;
    nu_a11y_node_t *node = acc_node_for_id(self, var_id);
    if (!state) return E_POINTER;
    state->vt = VT_I4;
    state->lVal = 0;
    if (!node) return E_INVALIDARG;
    if (node->actionable ||
        (node->role && (strcmp(node->role, "textbox") == 0 ||
                        strcmp(node->role, "input") == 0 ||
                        strcmp(node->role, "progressbar") == 0))) {
        state->lVal |= NU_STATE_FOCUSABLE;
    }
    if (node->actionable) state->lVal |= NU_STATE_FOCUSABLE;
    if (!node->enabled) state->lVal |= NU_STATE_UNAVAILABLE;
    if (node->checked) state->lVal |= NU_STATE_CHECKED;
    if (node->selected) state->lVal |= NU_STATE_SELECTED;
    if (node->role && strcmp(node->role, "treeitem") == 0) {
        if (node->expanded) state->lVal |= NU_STATE_EXPANDED;
        else state->lVal |= NU_STATE_COLLAPSED;
    }
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE acc_getHelp(
        IAccessible *This, VARIANT var_id, BSTR *help) {
    (void) This; (void) var_id;
    if (help) *help = NULL;
    return S_FALSE;
}

static HRESULT STDMETHODCALLTYPE acc_getHelpTopic(
        IAccessible *This, BSTR *file, VARIANT var_id, LONG *topic) {
    (void) This; (void) file; (void) var_id;
    if (topic) *topic = 0;
    return S_FALSE;
}

static HRESULT STDMETHODCALLTYPE acc_getKeyboardShortcut(
        IAccessible *This, VARIANT var_id, BSTR *shortcut) {
    (void) This; (void) var_id;
    if (shortcut) *shortcut = NULL;
    return S_FALSE;
}

static HRESULT STDMETHODCALLTYPE acc_getFocus(IAccessible *This, VARIANT *focus) {
    (void) This;
    if (!focus) return E_POINTER;
    focus->vt = VT_I4;
    focus->lVal = CHILDID_SELF;
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE acc_getSelection(IAccessible *This, VARIANT *selection) {
    (void) This;
    if (!selection) return E_POINTER;
    selection->vt = VT_EMPTY;
    return S_FALSE;
}

static HRESULT STDMETHODCALLTYPE acc_getDefaultAction(
        IAccessible *This, VARIANT var_id, BSTR *action) {
    nu_acc_t *self = (nu_acc_t *) This;
    nu_a11y_node_t *node = acc_node_for_id(self, var_id);
    if (action) *action = NULL;
    if (!node || !node->actionable) return S_FALSE;
    if (action) *action = utf8_bstr("click");
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE acc_select(
        IAccessible *This, LONG flags, VARIANT var_id) {
    (void) This; (void) flags; (void) var_id;
    return E_NOTIMPL;
}

static HRESULT STDMETHODCALLTYPE acc_location(
        IAccessible *This, LONG *left, LONG *top, LONG *width, LONG *height,
        VARIANT var_id) {
    RECT rect;
    (void) This; (void) var_id;
    if (!g_hwnd || !GetWindowRect(g_hwnd, &rect)) return E_FAIL;
    if (left) *left = rect.left;
    if (top) *top = rect.top;
    if (width) *width = rect.right - rect.left;
    if (height) *height = rect.bottom - rect.top;
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE acc_navigate(
        IAccessible *This, LONG nav_dir, VARIANT start, VARIANT *end) {
    (void) This; (void) nav_dir; (void) start;
    if (end) {
        end->vt = VT_EMPTY;
        return S_FALSE;
    }
    return E_POINTER;
}

static HRESULT STDMETHODCALLTYPE acc_hitTest(
        IAccessible *This, LONG x, LONG y, VARIANT *child) {
    POINT point;
    RECT rect;
    (void) This;
    if (!child) return E_POINTER;
    point.x = x;
    point.y = y;
    if (g_hwnd && GetWindowRect(g_hwnd, &rect) &&
        x >= rect.left && x < rect.right && y >= rect.top && y < rect.bottom) {
        child->vt = VT_I4;
        child->lVal = CHILDID_SELF;
        return S_OK;
    }
    child->vt = VT_EMPTY;
    return S_FALSE;
}

static HRESULT STDMETHODCALLTYPE acc_doDefaultAction(IAccessible *This, VARIANT var_id) {
    (void) This; (void) var_id;
    return E_NOTIMPL;
}

static HRESULT STDMETHODCALLTYPE acc_putName(
        IAccessible *This, VARIANT var_id, BSTR name) {
    (void) This; (void) var_id; (void) name;
    return E_NOTIMPL;
}

static HRESULT STDMETHODCALLTYPE acc_putValue(
        IAccessible *This, VARIANT var_id, BSTR value) {
    (void) This; (void) var_id; (void) value;
    return E_NOTIMPL;
}

static void a11y_ensure_root(void) {
    static int initialized;
    if (initialized) return;
    memset(&g_root_acc, 0, sizeof(g_root_acc));
    g_root_acc.acc.lpVtbl = &g_acc_vtbl;
    g_root_acc.refs = 1;
    g_root_acc.is_root = 1;
    g_root_acc.node = &g_a11y_tree;
    initialized = 1;
}

static const GUID NU_IID_IRawElementProviderSimple =
    {0xd6dd68d1, 0x86fd, 0x4332, {0x86, 0x66, 0x9a, 0xbe, 0xde, 0xa2, 0xd2, 0x4c}};
static const GUID NU_IID_IRawElementProviderFragment =
    {0xf7063da8, 0x8359, 0x439c, {0x92, 0x97, 0xbb, 0xc5, 0x29, 0x9a, 0x7d, 0x87}};
static const GUID NU_IID_IRawElementProviderFragmentRoot =
    {0x620ce2a5, 0xab8f, 0x40a9, {0x86, 0xcb, 0xde, 0x3c, 0x75, 0x59, 0x9b, 0x58}};
static const GUID NU_IID_IInvokeProvider =
    {0x54fcb24b, 0xe18e, 0x47a2, {0xb4, 0xd3, 0xec, 0xcb, 0xe7, 0x75, 0x99, 0xa2}};
static const GUID NU_IID_IValueProvider =
    {0xc7935180, 0x6fb3, 0x4201, {0xb1, 0x74, 0x7d, 0xf7, 0x3a, 0xdb, 0xf6, 0x4a}};
static const GUID NU_IID_IToggleProvider =
    {0x56d00bd0, 0xc4f4, 0x433c, {0xa8, 0x36, 0x1a, 0x52, 0xa5, 0x7e, 0x08, 0x92}};
static const GUID NU_IID_IRangeValueProvider =
    {0x36dc7aef, 0x33e6, 0x4691, {0xaf, 0xe1, 0x2b, 0xe7, 0x27, 0x4b, 0x3d, 0x33}};
static const GUID NU_IID_ITextProvider =
    {0x3589c92c, 0x63f3, 0x4367, {0x99, 0xbb, 0xad, 0xa6, 0x53, 0xb7, 0x7c, 0xf2}};
static const GUID NU_IID_ITextRangeProvider =
    {0x5347ad7b, 0xc355, 0x46f8, {0xaf, 0xf5, 0x90, 0x90, 0x33, 0x58, 0x2f, 0x63}};

static void uia_load_modules(void);
static void uia_ensure_root(void);
static void uia_notify_structure_changed(void);
static nu_uia_t *uia_provider_for_path(const char *path);
static nu_uia_t *uia_event_provider_for_path(const char *path);
static void uia_release_object(nu_uia_t *object);
static void uia_set_vtables(nu_uia_t *object, int is_root);

static int uia_role_is(const nu_a11y_node_t *node, const char *role) {
    return node && node->role && strcmp(node->role, role) == 0;
}

static int uia_supports_invoke_node(const nu_a11y_node_t *node) {
    return node && node->actionable && uia_role_is(node, "button");
}

static int uia_supports_value_node(const nu_a11y_node_t *node) {
    return node && (uia_role_is(node, "textbox") || uia_role_is(node, "input") ||
                    uia_role_is(node, "progressbar") ||
                    uia_role_is(node, "slider") ||
                    uia_role_is(node, "combobox"));
}

static int uia_supports_text_node(const nu_a11y_node_t *node) {
    return node && (uia_role_is(node, "textbox") || uia_role_is(node, "input"));
}

static int uia_supports_toggle_node(const nu_a11y_node_t *node) {
    return node && (uia_role_is(node, "checkbox") ||
                    uia_role_is(node, "radio") ||
                    uia_role_is(node, "switch"));
}

static int uia_supports_range_value_node(const nu_a11y_node_t *node) {
    return node && node->range_value &&
           (uia_role_is(node, "progressbar") || uia_role_is(node, "slider"));
}

static int uia_is_focusable_node(const nu_a11y_node_t *node) {
    return node && (node->actionable || uia_role_is(node, "textbox") ||
                    uia_role_is(node, "input") ||
                    uia_role_is(node, "progressbar") ||
                    uia_role_is(node, "radio") ||
                    uia_role_is(node, "switch") ||
                    uia_role_is(node, "slider") ||
                    uia_role_is(node, "combobox") ||
                    uia_role_is(node, "treeitem"));
}

static int uia_control_type_for(const nu_a11y_node_t *node, int is_root) {
    if (is_root) return NU_UIA_CT_WINDOW;
    if (!node || !node->role) return NU_UIA_CT_GROUP;
    if (strcmp(node->role, "button") == 0) return NU_UIA_CT_BUTTON;
    if (strcmp(node->role, "checkbox") == 0) return NU_UIA_CT_CHECKBOX;
    if (strcmp(node->role, "radio") == 0) return NU_UIA_CT_RADIOBUTTON;
    if (strcmp(node->role, "radiogroup") == 0) return NU_UIA_CT_GROUP;
    if (strcmp(node->role, "switch") == 0) return NU_UIA_CT_CHECKBOX;
    if (strcmp(node->role, "slider") == 0) return NU_UIA_CT_SLIDER;
    if (strcmp(node->role, "combobox") == 0) return NU_UIA_CT_COMBOBOX;
    if (strcmp(node->role, "tree") == 0) return NU_UIA_CT_TREE;
    if (strcmp(node->role, "treeitem") == 0) return NU_UIA_CT_TREEITEM;
    if (strcmp(node->role, "textbox") == 0 || strcmp(node->role, "input") == 0)
        return NU_UIA_CT_EDIT;
    if (strcmp(node->role, "progressbar") == 0) return NU_UIA_CT_PROGRESSBAR;
    if (strcmp(node->role, "text") == 0 || strcmp(node->role, "status") == 0 ||
        strcmp(node->role, "presentation") == 0)
        return NU_UIA_CT_TEXT;
    if (strcmp(node->role, "separator") == 0) return NU_UIA_CT_SEPARATOR;
    if (strcmp(node->role, "grid") == 0) return NU_UIA_CT_DATAGRID;
    if (strcmp(node->role, "list") == 0) return 50008;
    return NU_UIA_CT_GROUP;
}

static unsigned uia_hash_path(const char *path) {
    unsigned hash = 2166136261u;
    if (!path) path = "";
    while (*path) {
        hash ^= (unsigned char) *path++;
        hash *= 16777619u;
    }
    return hash ? hash : 1u;
}

static nu_a11y_node_t *a11y_find_path_locked(const char *path) {
    nu_a11y_node_t *node = &g_a11y_tree;
    const char *p;
    if (!g_a11y_tree_valid || !path || path[0] != '0') return NULL;
    p = path + 1;
    while (*p) {
        int index = 0;
        if (*p != '.') return NULL;
        p++;
        if (*p < '0' || *p > '9') return NULL;
        while (*p >= '0' && *p <= '9') {
            index = index * 10 + (*p - '0');
            p++;
        }
        if (index < 0 || index >= node->child_count) return NULL;
        node = &node->children[index];
    }
    return node;
}

static void uia_child_path(const char *parent, int index, char *out, size_t size) {
    if (!out || size == 0) return;
    if (parent && parent[0]) snprintf(out, size, "%s.%d", parent, index);
    else snprintf(out, size, "0.%d", index);
}

static void uia_parent_path(const char *path, char *out, size_t size, int *index) {
    const char *dot;
    size_t length;
    if (index) *index = -1;
    if (!out || size == 0) return;
    out[0] = 0;
    if (!path) return;
    dot = strrchr(path, '.');
    if (!dot) {
        snprintf(out, size, "0");
        return;
    }
    length = (size_t) (dot - path);
    if (length >= size) length = size - 1;
    memcpy(out, path, length);
    out[length] = 0;
    if (index) *index = atoi(dot + 1);
}

static nu_uia_t *uia_alloc_provider(const char *path) {
    nu_uia_t *object = (nu_uia_t *) calloc(1, sizeof(nu_uia_t));
    char parent[256];
    int parent_index = -1;
    if (!object) return NULL;
    object->simple.lpVtbl = NULL;
    object->refs = 1;
    object->is_root = 0;
    object->path = dup_string(path);
    if (!object->path) {
        free(object);
        return NULL;
    }
    uia_parent_path(path, parent, sizeof(parent), &parent_index);
    object->parent_path = dup_string(parent);
    object->index = parent_index;
    return object;
}

static void uia_ensure_root(void) {
    if (g_uia_root_initialized) return;
    memset(&g_root_uia, 0, sizeof(g_root_uia));
    g_root_uia.refs = 1;
    g_root_uia.is_root = 1;
    g_root_uia.path = (char *) "0";
    g_root_uia.parent_path = NULL;
    g_root_uia.index = -1;
    uia_set_vtables(&g_root_uia, 1);
    g_uia_root_initialized = 1;
}

static void uia_load_modules(void) {
    HMODULE oleaut32;
    if (g_uia_loaded) return;
    g_uia_loaded = 1;
    g_uia_core = LoadLibraryW(L"UIAutomationCore.dll");
    if (g_uia_core) {
        g_uia_return_raw_element_provider =
            (LRESULT (WINAPI *)(HWND, WPARAM, LPARAM, void *))
            (void *) GetProcAddress(g_uia_core, "UiaReturnRawElementProvider");
        g_uia_host_provider_from_hwnd =
            (HRESULT (WINAPI *)(HWND, void **))
            (void *) GetProcAddress(g_uia_core, "UiaHostProviderFromHwnd");
        g_uia_raise_structure_changed =
            (HRESULT (WINAPI *)(void *, int, int *, int))
            (void *) GetProcAddress(g_uia_core, "UiaRaiseStructureChangedEvent");
        g_uia_raise_automation_event =
            (HRESULT (WINAPI *)(void *, int))
            (void *) GetProcAddress(g_uia_core, "UiaRaiseAutomationEvent");
        g_uia_raise_property_changed =
            (HRESULT (WINAPI *)(void *, int, VARIANT, VARIANT))
            (void *) GetProcAddress(g_uia_core, "UiaRaiseAutomationPropertyChangedEvent");
    }
    oleaut32 = LoadLibraryW(L"oleaut32.dll");
    if (oleaut32) {
        g_safe_array_create_vector =
            (SAFEARRAY *(WINAPI *)(VARTYPE, LONG, ULONG))
            (void *) GetProcAddress(oleaut32, "SafeArrayCreateVector");
        g_safe_array_put_element =
            (HRESULT (WINAPI *)(SAFEARRAY *, LONG *, void *))
            (void *) GetProcAddress(oleaut32, "SafeArrayPutElement");
        g_safe_array_access_data =
            (HRESULT (WINAPI *)(SAFEARRAY *, void **))
            (void *) GetProcAddress(oleaut32, "SafeArrayAccessData");
        g_safe_array_unaccess_data =
            (HRESULT (WINAPI *)(SAFEARRAY *))
            (void *) GetProcAddress(oleaut32, "SafeArrayUnaccessData");
    }
    if (g_uia_return_raw_element_provider) {
        fprintf(stderr,
                "native: windows-uia UIAutomationCore.dll UiaReturnRawElementProvider ready"
                " patterns ITextProvider ITextRangeProvider IToggleProvider IRangeValueProvider"
                " events UiaRaiseAutomationEvent UiaRaiseStructureChangedEvent\n");
    } else {
        fprintf(stderr, "native: UIAutomationCore.dll unavailable; MSAA remains active\n");
    }
}

static void uia_variant_bool(VARIANT *value, int enabled) {
    memset(value, 0, sizeof(*value));
    value->vt = VT_BOOL;
    value->boolVal = enabled ? VARIANT_TRUE : VARIANT_FALSE;
}

static void uia_variant_i4(VARIANT *value, int number) {
    memset(value, 0, sizeof(*value));
    value->vt = VT_I4;
    value->lVal = number;
}

static void uia_variant_bstr(VARIANT *value, const char *text) {
    memset(value, 0, sizeof(*value));
    if (text && text[0]) {
        BSTR bstr = utf8_bstr(text);
        if (bstr) {
            value->vt = VT_BSTR;
            value->bstrVal = bstr;
        }
    }
}

static void uia_variant_r8(VARIANT *value, double number) {
    memset(value, 0, sizeof(*value));
    value->vt = VT_R8;
    value->dblVal = number;
}

static void uia_variant_clear(VARIANT *value) {
    if (value && value->vt == VT_BSTR && value->bstrVal) {
        if (g_sys_free_string) g_sys_free_string(value->bstrVal);
        value->vt = VT_EMPTY;
        value->bstrVal = NULL;
    }
}

static int uia_supports_invoke_path(const char *path) {
    int supported;
    AcquireSRWLockShared(&g_a11y_lock);
    supported = uia_supports_invoke_node(a11y_find_path_locked(path));
    ReleaseSRWLockShared(&g_a11y_lock);
    return supported;
}

static int uia_supports_value_path(const char *path) {
    int supported;
    AcquireSRWLockShared(&g_a11y_lock);
    supported = uia_supports_value_node(a11y_find_path_locked(path));
    ReleaseSRWLockShared(&g_a11y_lock);
    return supported;
}

static int uia_supports_text_path(const char *path) {
    int supported;
    AcquireSRWLockShared(&g_a11y_lock);
    supported = uia_supports_text_node(a11y_find_path_locked(path));
    ReleaseSRWLockShared(&g_a11y_lock);
    return supported;
}

static int uia_supports_toggle_path(const char *path) {
    int supported;
    AcquireSRWLockShared(&g_a11y_lock);
    supported = uia_supports_toggle_node(a11y_find_path_locked(path));
    ReleaseSRWLockShared(&g_a11y_lock);
    return supported;
}

static int uia_supports_range_value_path(const char *path) {
    int supported;
    AcquireSRWLockShared(&g_a11y_lock);
    supported = uia_supports_range_value_node(a11y_find_path_locked(path));
    ReleaseSRWLockShared(&g_a11y_lock);
    return supported;
}

static HRESULT uia_query_object(nu_uia_t *object, REFIID riid, void **out) {
    if (!out) return E_POINTER;
    if (IsEqualGUID(riid, &NU_IID_IUnknown)) {
        InterlockedIncrement(&object->refs);
        *out = &object->simple;
        return S_OK;
    }
    if (IsEqualGUID(riid, &NU_IID_IRawElementProviderSimple)) {
        InterlockedIncrement(&object->refs);
        *out = &object->simple;
        return S_OK;
    }
    if (IsEqualGUID(riid, &NU_IID_IRawElementProviderFragment)) {
        InterlockedIncrement(&object->refs);
        *out = &object->fragment;
        return S_OK;
    }
    if (IsEqualGUID(riid, &NU_IID_IRawElementProviderFragmentRoot) && object->is_root) {
        InterlockedIncrement(&object->refs);
        *out = &object->fragment_root;
        return S_OK;
    }
    if (IsEqualGUID(riid, &NU_IID_IInvokeProvider) && uia_supports_invoke_path(object->path)) {
        InterlockedIncrement(&object->refs);
        *out = &object->invoke;
        return S_OK;
    }
    if (IsEqualGUID(riid, &NU_IID_IValueProvider) && uia_supports_value_path(object->path)) {
        InterlockedIncrement(&object->refs);
        *out = &object->value;
        return S_OK;
    }
    if (IsEqualGUID(riid, &NU_IID_IToggleProvider) && uia_supports_toggle_path(object->path)) {
        InterlockedIncrement(&object->refs);
        *out = &object->toggle;
        return S_OK;
    }
    if (IsEqualGUID(riid, &NU_IID_IRangeValueProvider) && uia_supports_range_value_path(object->path)) {
        InterlockedIncrement(&object->refs);
        *out = &object->range_value;
        return S_OK;
    }
    if (IsEqualGUID(riid, &NU_IID_ITextProvider) && uia_supports_text_path(object->path)) {
        InterlockedIncrement(&object->refs);
        *out = &object->text;
        return S_OK;
    }
    *out = NULL;
    return E_NOINTERFACE;
}

static void uia_release_object(nu_uia_t *object) {
    if (!object) return;
    if (InterlockedDecrement(&object->refs) == 0 && !object->is_root) {
        free(object->path);
        free(object->parent_path);
        free(object);
    }
}

#define UIA_FROM_THIS(member) ((nu_uia_t *) ((char *) This - offsetof(nu_uia_t, member)))

#define UIA_IUNKNOWN_METHODS(name, member)                                             \
    static HRESULT STDMETHODCALLTYPE name##_QueryInterface(void *This, REFIID riid,    \
                                                           void **out) {                \
        return uia_query_object(UIA_FROM_THIS(member), riid, out);                     \
    }                                                                                  \
    static ULONG STDMETHODCALLTYPE name##_AddRef(void *This) {                         \
        return (ULONG) InterlockedIncrement(&UIA_FROM_THIS(member)->refs);             \
    }                                                                                  \
    static ULONG STDMETHODCALLTYPE name##_Release(void *This) {                        \
        uia_release_object(UIA_FROM_THIS(member));                                     \
        return 0;                                                                      \
    }

UIA_IUNKNOWN_METHODS(uia_simple, simple)
UIA_IUNKNOWN_METHODS(uia_fragment, fragment)
UIA_IUNKNOWN_METHODS(uia_fragment_root, fragment_root)
UIA_IUNKNOWN_METHODS(uia_invoke, invoke)
UIA_IUNKNOWN_METHODS(uia_value, value)
UIA_IUNKNOWN_METHODS(uia_toggle, toggle)
UIA_IUNKNOWN_METHODS(uia_range_value, range_value)
UIA_IUNKNOWN_METHODS(uia_text, text)

static HRESULT STDMETHODCALLTYPE uia_simple_get_ProviderOptions(void *This, int *options) {
    (void) This;
    if (!options) return E_POINTER;
    // Server-side provider, COM-threaded calls, and this provider sets focus.
    *options = 0x2 | 0x10 | 0x20;
    return S_OK;
}

static int uia_pattern_supported(const char *path, int pattern) {
    if (pattern == NU_UIA_PATTERN_INVOKE) return uia_supports_invoke_path(path);
    if (pattern == NU_UIA_PATTERN_VALUE) return uia_supports_value_path(path);
    if (pattern == NU_UIA_PATTERN_RANGE_VALUE) return uia_supports_range_value_path(path);
    if (pattern == NU_UIA_PATTERN_TEXT) return uia_supports_text_path(path);
    if (pattern == NU_UIA_PATTERN_TOGGLE) return uia_supports_toggle_path(path);
    return 0;
}

static HRESULT STDMETHODCALLTYPE uia_simple_GetPatternProvider(
        void *This, int pattern, void **out) {
    nu_uia_t *object = UIA_FROM_THIS(simple);
    if (!out) return E_POINTER;
    *out = NULL;
    if (!uia_pattern_supported(object->path, pattern)) return S_OK;
    InterlockedIncrement(&object->refs);
    if (pattern == NU_UIA_PATTERN_INVOKE) *out = &object->invoke;
    else if (pattern == NU_UIA_PATTERN_VALUE) *out = &object->value;
    else if (pattern == NU_UIA_PATTERN_RANGE_VALUE) *out = &object->range_value;
    else if (pattern == NU_UIA_PATTERN_TOGGLE) *out = &object->toggle;
    else if (pattern == NU_UIA_PATTERN_TEXT) *out = &object->text;
    else {
        InterlockedDecrement(&object->refs);
        return S_OK;
    }
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE uia_simple_GetPropertyValue(
        void *This, int property, VARIANT *value) {
    nu_uia_t *object = UIA_FROM_THIS(simple);
    nu_a11y_node_t *node;
    if (!value) return E_POINTER;
    memset(value, 0, sizeof(*value));
    AcquireSRWLockShared(&g_a11y_lock);
    node = a11y_find_path_locked(object->path);
    if (!node && !object->is_root) {
        ReleaseSRWLockShared(&g_a11y_lock);
        return S_FALSE;
    }
    switch (property) {
        case NU_UIA_PROP_CONTROL_TYPE:
            uia_variant_i4(value, uia_control_type_for(node, object->is_root));
            break;
        case NU_UIA_PROP_NAME:
            if (object->is_root) {
                wchar_t title[512];
                char utf8[2048];
                int length;
                GetWindowTextW(g_hwnd, title, 512);
                length = WideCharToMultiByte(CP_UTF8, 0, title, -1, utf8, sizeof(utf8), NULL, NULL);
                if (length > 0) uia_variant_bstr(value, utf8);
                else uia_variant_bstr(value, node ? (node->label ? node->label : node->role) : "NaxUI");
            } else {
                uia_variant_bstr(value, node ? (node->label ? node->label : node->role) : NULL);
            }
            break;
        case NU_UIA_PROP_VALUE_VALUE:
            uia_variant_bstr(value, node ? node->value : NULL);
            break;
        case NU_UIA_PROP_VALUE_IS_READ_ONLY:
            uia_variant_bool(value, 1);
            break;
        case NU_UIA_PROP_IS_VALUE_AVAILABLE:
            uia_variant_bool(value, uia_supports_value_node(node));
            break;
        case NU_UIA_PROP_IS_TEXT_AVAILABLE:
            uia_variant_bool(value, uia_supports_text_node(node));
            break;
        case NU_UIA_PROP_IS_TOGGLE_AVAILABLE:
            uia_variant_bool(value, uia_supports_toggle_node(node));
            break;
        case NU_UIA_PROP_IS_RANGE_VALUE_AVAILABLE:
            uia_variant_bool(value, uia_supports_range_value_node(node));
            break;
        case NU_UIA_PROP_TOGGLE_STATE:
            uia_variant_i4(value, node && node->checked ? 1 : 0);
            break;
        case NU_UIA_PROP_RANGE_VALUE_VALUE:
            if (uia_supports_range_value_node(node)) {
                uia_variant_r8(value, (double) atoi(node->value ? node->value : "0"));
            }
            break;
        case NU_UIA_PROP_RANGE_VALUE_IS_READ_ONLY:
            uia_variant_bool(value, uia_supports_range_value_node(node) ? 0 : 1);
            break;
        case NU_UIA_PROP_RANGE_VALUE_MINIMUM:
            if (uia_supports_range_value_node(node)) uia_variant_r8(value, (double) node->min);
            break;
        case NU_UIA_PROP_RANGE_VALUE_MAXIMUM:
            if (uia_supports_range_value_node(node)) {
                int maximum = node->max > node->min ? node->max : node->min + 100;
                uia_variant_r8(value, (double) maximum);
            }
            break;
        case NU_UIA_PROP_RANGE_VALUE_LARGE_CHANGE:
            if (uia_supports_range_value_node(node)) {
                int maximum = node->max > node->min ? node->max : node->min + 100;
                double change = (double) (maximum - node->min) / 10.0;
                if (change < 1.0) change = 1.0;
                uia_variant_r8(value, change);
            }
            break;
        case NU_UIA_PROP_RANGE_VALUE_SMALL_CHANGE:
            if (uia_supports_range_value_node(node)) uia_variant_r8(value, 1.0);
            break;
        case NU_UIA_PROP_IS_ENABLED:
            uia_variant_bool(value, node ? node->enabled : 1);
            break;
        case NU_UIA_PROP_IS_KEYBOARD_FOCUSABLE:
            uia_variant_bool(value, object->is_root ? 1 : uia_is_focusable_node(node));
            break;
        case NU_UIA_PROP_HAS_KEYBOARD_FOCUS:
            uia_variant_bool(value, node && g_a11y_sel_active &&
                                    g_a11y_sel_path[0] &&
                                    strcmp(g_a11y_sel_path, object->path) == 0);
            break;
        case NU_UIA_PROP_IS_CONTROL_ELEMENT:
        case NU_UIA_PROP_IS_CONTENT_ELEMENT:
            uia_variant_bool(value, 1);
            break;
        case NU_UIA_PROP_IS_OFFSCREEN:
            uia_variant_bool(value, 0);
            break;
        case NU_UIA_PROP_AUTOMATION_ID:
            uia_variant_bstr(value, object->path);
            break;
        case NU_UIA_PROP_CLASS_NAME:
            uia_variant_bstr(value, "NaxUIWin32");
            break;
        case NU_UIA_PROP_FRAMEWORK_ID:
            uia_variant_bstr(value, "NaxUI");
            break;
        case NU_UIA_PROP_HELP_TEXT:
            uia_variant_bstr(value, node ? node->hint : NULL);
            break;
        case NU_UIA_PROP_PROCESS_ID:
            uia_variant_i4(value, (int) GetCurrentProcessId());
            break;
        case NU_UIA_PROP_NATIVE_WINDOW_HANDLE:
            // Only the fragment root maps to the real HWND. Child fragments
            // must not report the host handle or UIA folds every node into the
            // same window element.
            if (object->is_root) uia_variant_i4(value, (int) (INT_PTR) g_hwnd);
            break;
        default:
            break;
    }
    ReleaseSRWLockShared(&g_a11y_lock);
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE uia_simple_get_HostRawElementProvider(
        void *This, void **out) {
    nu_uia_t *object = UIA_FROM_THIS(simple);
    if (!out) return E_POINTER;
    *out = NULL;
    if (!object->is_root || !g_uia_host_provider_from_hwnd || !g_hwnd) return S_OK;
    return g_uia_host_provider_from_hwnd(g_hwnd, out);
}

static HRESULT STDMETHODCALLTYPE uia_fragment_Navigate(
        void *This, int direction, void **out) {
    nu_uia_t *object = UIA_FROM_THIS(fragment);
    nu_a11y_node_t *node;
    nu_uia_t *provider;
    char path[256];
    char parent[256];
    int index = -1;
    if (!out) return E_POINTER;
    *out = NULL;
    if (direction == 0) {
        if (object->is_root) return S_FALSE;
        provider = uia_provider_for_path(object->parent_path);
        if (!provider) return E_OUTOFMEMORY;
        *out = &provider->fragment;
        return S_OK;
    }
    AcquireSRWLockShared(&g_a11y_lock);
    node = a11y_find_path_locked(object->path);
    if (!node) {
        ReleaseSRWLockShared(&g_a11y_lock);
        return S_FALSE;
    }
    if (direction == 1 || direction == 2) {
        int parent_index = -1;
        nu_a11y_node_t *parent_node;
        uia_parent_path(object->path, parent, sizeof(parent), &parent_index);
        parent_node = a11y_find_path_locked(parent);
        if (!parent_node || parent_index < 0) {
            ReleaseSRWLockShared(&g_a11y_lock);
            return S_FALSE;
        }
        index = parent_index + (direction == 1 ? 1 : -1);
        if (index < 0 || index >= parent_node->child_count) {
            ReleaseSRWLockShared(&g_a11y_lock);
            return S_FALSE;
        }
        uia_child_path(parent, index, path, sizeof(path));
    } else if (direction == 3 || direction == 4) {
        if (node->child_count <= 0) {
            ReleaseSRWLockShared(&g_a11y_lock);
            return S_FALSE;
        }
        index = direction == 3 ? 0 : node->child_count - 1;
        uia_child_path(object->path, index, path, sizeof(path));
    } else {
        ReleaseSRWLockShared(&g_a11y_lock);
        return S_FALSE;
    }
    ReleaseSRWLockShared(&g_a11y_lock);
    provider = uia_provider_for_path(path);
    if (!provider) return E_OUTOFMEMORY;
    *out = &provider->fragment;
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE uia_fragment_GetRuntimeId(void *This, SAFEARRAY **out) {
    nu_uia_t *object = UIA_FROM_THIS(fragment);
    LONG index;
    int values[2];
    SAFEARRAY *array;
    if (!out) return E_POINTER;
    *out = NULL;
    if (!g_safe_array_create_vector || !g_safe_array_put_element) return E_FAIL;
    array = g_safe_array_create_vector(VT_I4, 0, 2);
    if (!array) return E_OUTOFMEMORY;
    values[0] = NU_UIA_APPEND_RUNTIME_ID;
    values[1] = (int) uia_hash_path(object->path);
    index = 0;
    if (FAILED(g_safe_array_put_element(array, &index, &values[0]))) return E_FAIL;
    index = 1;
    if (FAILED(g_safe_array_put_element(array, &index, &values[1]))) return E_FAIL;
    *out = array;
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE uia_fragment_get_BoundingRectangle(
        void *This, nu_uia_rect_t *out) {
    nu_uia_t *object = UIA_FROM_THIS(fragment);
    nu_a11y_node_t *node = NULL;
    POINT origin;
    RECT client;
    int x = 0;
    int y = 0;
    int w = 0;
    int h = 0;
    if (!out) return E_POINTER;
    if (object->is_root) {
        if (!g_hwnd || !GetClientRect(g_hwnd, &client)) return E_FAIL;
        x = 0;
        y = 0;
        w = client.right - client.left;
        h = client.bottom - client.top;
    } else {
        AcquireSRWLockShared(&g_a11y_lock);
        node = a11y_find_path_locked(object->path);
        if (node) {
            x = node->x;
            y = node->y;
            w = node->w;
            h = node->h;
        }
        ReleaseSRWLockShared(&g_a11y_lock);
        if (!node) return S_FALSE;
    }
    origin.x = x;
    origin.y = y;
    if (g_hwnd && ClientToScreen(g_hwnd, &origin)) {
        out->left = (double) origin.x;
        out->top = (double) origin.y;
    } else {
        out->left = (double) x;
        out->top = (double) y;
    }
    out->width = (double) w;
    out->height = (double) h;
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE uia_fragment_GetEmbeddedFragmentRoots(
        void *This, SAFEARRAY **out) {
    (void) This;
    if (!out) return E_POINTER;
    *out = NULL;
    return S_OK;
}

static void uia_click_node(const nu_a11y_node_t *node) {
    int x;
    int y;
    if (!g_hwnd || !node) return;
    x = node->x + node->w / 2;
    y = node->y + node->h / 2;
    PostMessageW(g_hwnd, WM_LBUTTONDOWN, MK_LBUTTON, MAKELPARAM(x, y));
    PostMessageW(g_hwnd, WM_LBUTTONUP, 0, MAKELPARAM(x, y));
}

static HRESULT STDMETHODCALLTYPE uia_fragment_SetFocus(void *This) {
    nu_uia_t *object = UIA_FROM_THIS(fragment);
    nu_a11y_node_t *node;
    if (g_hwnd) SetFocus(g_hwnd);
    if (object->is_root) return g_hwnd ? S_OK : E_FAIL;
    AcquireSRWLockShared(&g_a11y_lock);
    node = a11y_find_path_locked(object->path);
    if (node && (uia_role_is(node, "textbox") || uia_role_is(node, "input")))
        uia_click_node(node);
    ReleaseSRWLockShared(&g_a11y_lock);
    return node ? S_OK : S_FALSE;
}

static HRESULT STDMETHODCALLTYPE uia_fragment_get_FragmentRoot(void *This, void **out) {
    (void) This;
    if (!out) return E_POINTER;
    *out = NULL;
    uia_ensure_root();
    InterlockedIncrement(&g_root_uia.refs);
    *out = &g_root_uia.fragment_root;
    return S_OK;
}

static void uia_hit_walk_locked(nu_a11y_node_t *node, const char *path,
                                int x, int y, char *best, size_t best_size) {
    int i;
    if (!node) return;
    if (x >= node->x && x < node->x + node->w &&
        y >= node->y && y < node->y + node->h) {
        snprintf(best, best_size, "%s", path);
        for (i = 0; i < node->child_count; i++) {
            char child[256];
            uia_child_path(path, i, child, sizeof(child));
            uia_hit_walk_locked(&node->children[i], child, x, y, best, best_size);
        }
    }
}

static HRESULT STDMETHODCALLTYPE uia_fragment_root_ElementProviderFromPoint(
        void *This, double x, double y, void **out) {
    nu_uia_t *object = UIA_FROM_THIS(fragment_root);
    POINT point;
    char best[256];
    nu_uia_t *provider;
    (void) object;
    if (!out) return E_POINTER;
    *out = NULL;
    point.x = (LONG) x;
    point.y = (LONG) y;
    if (!g_hwnd || !ScreenToClient(g_hwnd, &point)) return S_FALSE;
    AcquireSRWLockShared(&g_a11y_lock);
    snprintf(best, sizeof(best), "%s", "0");
    uia_hit_walk_locked(&g_a11y_tree, "0", point.x, point.y, best, sizeof(best));
    ReleaseSRWLockShared(&g_a11y_lock);
    provider = uia_provider_for_path(best);
    if (!provider) return E_OUTOFMEMORY;
    *out = &provider->fragment;
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE uia_fragment_root_GetFocus(void *This, void **out) {
    nu_uia_t *provider;
    char path[256];
    (void) This;
    if (!out) return E_POINTER;
    *out = NULL;
    path[0] = 0;
    AcquireSRWLockShared(&g_a11y_lock);
    if (g_a11y_sel_active && g_a11y_sel_path[0]) {
        snprintf(path, sizeof(path), "%s", g_a11y_sel_path);
    }
    ReleaseSRWLockShared(&g_a11y_lock);
    if (path[0] && (provider = uia_provider_for_path(path)) != NULL) {
        *out = &provider->fragment;
        return S_OK;
    }
    uia_ensure_root();
    InterlockedIncrement(&g_root_uia.refs);
    *out = &g_root_uia.fragment;
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE uia_invoke_Invoke(void *This) {
    nu_uia_t *object = UIA_FROM_THIS(invoke);
    nu_a11y_node_t *node;
    AcquireSRWLockShared(&g_a11y_lock);
    node = a11y_find_path_locked(object->path);
    if (!uia_supports_invoke_node(node)) {
        ReleaseSRWLockShared(&g_a11y_lock);
        return S_FALSE;
    }
    uia_click_node(node);
    ReleaseSRWLockShared(&g_a11y_lock);
    if (g_uia_raise_automation_event) {
        g_uia_raise_automation_event((void *) &object->simple,
                                     NU_UIA_EVENT_INVOKE_INVOKED);
    }
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE uia_value_SetValue(void *This, LPCWSTR value) {
    (void) This;
    (void) value;
    return E_ACCESSDENIED;
}

static HRESULT STDMETHODCALLTYPE uia_value_get_Value(void *This, BSTR *out) {
    nu_uia_t *object = UIA_FROM_THIS(value);
    nu_a11y_node_t *node;
    if (!out) return E_POINTER;
    *out = NULL;
    AcquireSRWLockShared(&g_a11y_lock);
    node = a11y_find_path_locked(object->path);
    if (uia_supports_value_node(node)) {
        *out = utf8_bstr(node->value ? node->value : "");
    }
    ReleaseSRWLockShared(&g_a11y_lock);
    return *out ? S_OK : S_FALSE;
}

static HRESULT STDMETHODCALLTYPE uia_value_get_IsReadOnly(void *This, BOOL *out) {
    (void) This;
    if (!out) return E_POINTER;
    *out = TRUE;
    return S_OK;
}

// ---------------------------------------------------------------------------
// UI Automation pattern object model extensions.
//
// Toggle: only checkbox nodes. RangeValue: only progressbar/slider nodes that
// advertise an on_range handler (core sets `rangeValue` for those). Text: only
// textbox/input nodes; ranges are UTF-16 offsets over the node's UTF-8 value.
// A pattern that a node cannot honestly support returns no interface.
// ---------------------------------------------------------------------------

static nu_uia_text_range_t *uia_text_range_new(const char *path, int start, int end);
static void uia_raise_selection_event(const char *path);
static void uia_raise_text_changed_event(const char *path);

static int uia_str_differs(const char *a, const char *b) {
    if (!a && !b) return 0;
    if (!a) return b && b[0] != 0;
    if (!b) return a[0] != 0;
    return strcmp(a, b) != 0;
}

static int uia_range_text_len_locked(const char *path) {
    nu_a11y_node_t *node = a11y_find_path_locked(path);
    return node ? utf8_text_utf16_length(node->value) : 0;
}

static wchar_t *uia_wide_alloc(const char *text, int *len_out) {
    int cap;
    int length;
    wchar_t *wide;
    if (!text) text = "";
    cap = utf8_text_utf16_length(text) + 2;
    wide = (wchar_t *) malloc((size_t) cap * sizeof(wchar_t));
    if (!wide) return NULL;
    length = utf8_to_utf16(text, wide, cap);
    if (length < 0) length = 0;
    wide[length] = 0;
    if (len_out) *len_out = length;
    return wide;
}

static int uia_line_start(const wchar_t *wide, int length, int at) {
    int i = at;
    if (i < 0) i = 0;
    if (i > length) i = length;
    while (i > 0) {
        if (wide[i - 1] == L'\n') break;
        i--;
    }
    return i;
}

static int uia_line_end(const wchar_t *wide, int length, int at) {
    int i = at;
    if (i < 0) i = 0;
    if (i > length) i = length;
    while (i < length) {
        if (wide[i] == L'\n') return i;
        i++;
    }
    return length;
}

static int uia_line_step(const wchar_t *wide, int length, int at, int direction) {
    if (direction > 0) {
        int i = at;
        if (i < 0) i = 0;
        if (i > length) i = length;
        while (i < length) {
            if (wide[i] == L'\n') return i + 1;
            i++;
        }
        return length;
    }
    if (direction < 0) {
        int i = at;
        if (i <= 0) return 0;
        if (i > length) i = length;
        i = uia_line_start(wide, length, i);
        if (i <= 0) return 0;
        return uia_line_start(wide, length, i - 1);
    }
    return at;
}

static int uia_clamp_units(int value, int length) {
    if (value < 0) return 0;
    if (value > length) return length;
    return value;
}

// ---- Toggle -----------------------------------------------------------------

static HRESULT STDMETHODCALLTYPE uia_toggle_Toggle(void *This) {
    nu_uia_t *object = UIA_FROM_THIS(toggle);
    nu_a11y_node_t *node;
    int old_state;
    int new_state;
    AcquireSRWLockShared(&g_a11y_lock);
    node = a11y_find_path_locked(object->path);
    if (!uia_supports_toggle_node(node)) {
        ReleaseSRWLockShared(&g_a11y_lock);
        return S_FALSE;
    }
    old_state = node->checked ? 1 : 0;
    new_state = old_state ? 0 : 1;
    uia_click_node(node);
    ReleaseSRWLockShared(&g_a11y_lock);
    if (g_uia_raise_property_changed) {
        VARIANT before;
        VARIANT after;
        uia_variant_i4(&before, old_state);
        uia_variant_i4(&after, new_state);
        g_uia_raise_property_changed((void *) &object->simple,
                                     NU_UIA_PROP_TOGGLE_STATE, before, after);
    }
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE uia_toggle_get_ToggleState(void *This, int *out) {
    nu_uia_t *object = UIA_FROM_THIS(toggle);
    nu_a11y_node_t *node;
    if (!out) return E_POINTER;
    *out = 0;
    AcquireSRWLockShared(&g_a11y_lock);
    node = a11y_find_path_locked(object->path);
    if (uia_supports_toggle_node(node)) *out = node->checked ? 1 : 0;
    ReleaseSRWLockShared(&g_a11y_lock);
    return S_OK;
}

// ---- RangeValue -------------------------------------------------------------

static int uia_range_old_value_locked(const nu_a11y_node_t *node) {
    if (!node || !node->value) return 0;
    return atoi(node->value);
}

static HRESULT STDMETHODCALLTYPE uia_range_value_SetValue(void *This, double value) {
    nu_uia_t *object = UIA_FROM_THIS(range_value);
    nu_a11y_node_t *node;
    int minimum;
    int maximum;
    int old_value;
    int new_value;
    AcquireSRWLockShared(&g_a11y_lock);
    node = a11y_find_path_locked(object->path);
    if (!uia_supports_range_value_node(node)) {
        ReleaseSRWLockShared(&g_a11y_lock);
        return S_FALSE;
    }
    minimum = node->min;
    maximum = node->max;
    if (maximum <= minimum) maximum = minimum + 100;
    old_value = uia_range_old_value_locked(node);
    new_value = (int) (value < 0 ? value - 0.5 : value + 0.5);
    if (new_value < minimum) new_value = minimum;
    if (new_value > maximum) new_value = maximum;
    event_push_range_value(nui_focus_window_id(), object->path, new_value);
    ReleaseSRWLockShared(&g_a11y_lock);
    if (g_uia_raise_property_changed) {
        VARIANT before;
        VARIANT after;
        uia_variant_r8(&before, (double) old_value);
        uia_variant_r8(&after, (double) new_value);
        g_uia_raise_property_changed((void *) &object->simple,
                                     NU_UIA_PROP_RANGE_VALUE_VALUE, before, after);
    }
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE uia_range_value_get_Value(void *This, double *out) {
    nu_uia_t *object = UIA_FROM_THIS(range_value);
    nu_a11y_node_t *node;
    if (!out) return E_POINTER;
    *out = 0;
    AcquireSRWLockShared(&g_a11y_lock);
    node = a11y_find_path_locked(object->path);
    if (uia_supports_range_value_node(node)) *out = (double) uia_range_old_value_locked(node);
    ReleaseSRWLockShared(&g_a11y_lock);
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE uia_range_value_get_IsReadOnly(void *This, BOOL *out) {
    nu_uia_t *object = UIA_FROM_THIS(range_value);
    nu_a11y_node_t *node;
    if (!out) return E_POINTER;
    AcquireSRWLockShared(&g_a11y_lock);
    node = a11y_find_path_locked(object->path);
    *out = uia_supports_range_value_node(node) ? FALSE : TRUE;
    ReleaseSRWLockShared(&g_a11y_lock);
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE uia_range_value_get_Maximum(void *This, double *out) {
    nu_uia_t *object = UIA_FROM_THIS(range_value);
    nu_a11y_node_t *node;
    if (!out) return E_POINTER;
    *out = 0;
    AcquireSRWLockShared(&g_a11y_lock);
    node = a11y_find_path_locked(object->path);
    if (uia_supports_range_value_node(node)) {
        *out = (double) (node->max > node->min ? node->max : node->min + 100);
    }
    ReleaseSRWLockShared(&g_a11y_lock);
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE uia_range_value_get_Minimum(void *This, double *out) {
    nu_uia_t *object = UIA_FROM_THIS(range_value);
    nu_a11y_node_t *node;
    if (!out) return E_POINTER;
    *out = 0;
    AcquireSRWLockShared(&g_a11y_lock);
    node = a11y_find_path_locked(object->path);
    if (uia_supports_range_value_node(node)) *out = (double) node->min;
    ReleaseSRWLockShared(&g_a11y_lock);
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE uia_range_value_get_LargeChange(void *This, double *out) {
    double minimum = 0;
    double maximum = 0;
    uia_range_value_get_Minimum(This, &minimum);
    uia_range_value_get_Maximum(This, &maximum);
    if (!out) return E_POINTER;
    *out = (maximum - minimum) / 10.0;
    if (*out < 1.0) *out = 1.0;
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE uia_range_value_get_SmallChange(void *This, double *out) {
    (void) This;
    if (!out) return E_POINTER;
    *out = 1.0;
    return S_OK;
}

// ---- Text range -------------------------------------------------------------

static HRESULT STDMETHODCALLTYPE uia_text_range_QueryInterface(
        void *This, REFIID riid, void **out) {
    nu_uia_text_range_t *range = (nu_uia_text_range_t *) This;
    if (!out) return E_POINTER;
    if (IsEqualGUID(riid, &NU_IID_IUnknown) ||
        IsEqualGUID(riid, &NU_IID_ITextRangeProvider)) {
        InterlockedIncrement(&range->refs);
        *out = This;
        return S_OK;
    }
    *out = NULL;
    return E_NOINTERFACE;
}

static ULONG STDMETHODCALLTYPE uia_text_range_AddRef(void *This) {
    return (ULONG) InterlockedIncrement(&((nu_uia_text_range_t *) This)->refs);
}

static ULONG STDMETHODCALLTYPE uia_text_range_Release(void *This) {
    nu_uia_text_range_t *range = (nu_uia_text_range_t *) This;
    ULONG refs = (ULONG) InterlockedDecrement(&range->refs);
    if (refs == 0) {
        free(range->path);
        free(range);
    }
    return refs;
}

static HRESULT STDMETHODCALLTYPE uia_text_range_Clone(void *This, void **out) {
    nu_uia_text_range_t *range = (nu_uia_text_range_t *) This;
    nu_uia_text_range_t *clone;
    if (!out) return E_POINTER;
    *out = NULL;
    clone = uia_text_range_new(range->path, range->start, range->end);
    if (!clone) return E_OUTOFMEMORY;
    *out = clone;
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE uia_text_range_Compare(
        void *This, void *other, BOOL *out) {
    nu_uia_text_range_t *range = (nu_uia_text_range_t *) This;
    nu_uia_text_range_t *peer = (nu_uia_text_range_t *) other;
    if (!out) return E_POINTER;
    if (!peer || strcmp(range->path, peer->path) != 0) return E_INVALIDARG;
    *out = (range->start == peer->start && range->end == peer->end) ? TRUE : FALSE;
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE uia_text_range_CompareEndpoints(
        void *This, int endpoint, void *other, int other_endpoint, int *out) {
    nu_uia_text_range_t *range = (nu_uia_text_range_t *) This;
    nu_uia_text_range_t *peer = (nu_uia_text_range_t *) other;
    int value;
    int peer_value;
    if (!out) return E_POINTER;
    if (!peer || strcmp(range->path, peer->path) != 0) return E_INVALIDARG;
    value = endpoint == NU_UIA_TEXT_ENDPOINT_END ? range->end : range->start;
    peer_value = other_endpoint == NU_UIA_TEXT_ENDPOINT_END ? peer->end : peer->start;
    *out = value - peer_value;
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE uia_text_range_ExpandToEnclosingUnit(
        void *This, int unit) {
    nu_uia_text_range_t *range = (nu_uia_text_range_t *) This;
    nu_a11y_node_t *node;
    wchar_t *wide = NULL;
    int length = 0;
    int start;
    int end;
    AcquireSRWLockShared(&g_a11y_lock);
    node = a11y_find_path_locked(range->path);
    length = node ? utf8_text_utf16_length(node->value) : 0;
    start = uia_clamp_units(range->start, length);
    end = uia_clamp_units(range->end, length);
    if (end < start) {
        int swap = start;
        start = end;
        end = swap;
    }
    if (unit == NU_UIA_TEXT_UNIT_DOCUMENT) {
        start = 0;
        end = length;
    } else if (unit == NU_UIA_TEXT_UNIT_CHARACTER) {
        if (start < length) {
            if (end <= start) end = start + 1;
            else end = start + 1;
        } else {
            start = length;
            end = length;
        }
    } else if (unit == NU_UIA_TEXT_UNIT_LINE) {
        wide = uia_wide_alloc(node ? node->value : "", &length);
        if (wide) {
            int line_start = uia_line_start(wide, length, start);
            int line_end = end > start ? uia_line_end(wide, length, end - 1)
                                       : uia_line_end(wide, length, start);
            start = line_start;
            end = line_end < start ? start : line_end;
        }
    } else {
        ReleaseSRWLockShared(&g_a11y_lock);
        return E_INVALIDARG;
    }
    range->start = start;
    range->end = end;
    free(wide);
    ReleaseSRWLockShared(&g_a11y_lock);
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE uia_text_range_FindAttribute(
        void *This, int attribute, VARIANT value, BOOL backward, void **out) {
    (void) This;
    (void) attribute;
    (void) value;
    (void) backward;
    if (!out) return E_POINTER;
    *out = NULL;
    return S_FALSE;
}

static int uia_wide_equal_nocase(wchar_t a, wchar_t b) {
    if (a >= L'A' && a <= L'Z') a = (wchar_t) (a - L'A' + L'a');
    if (b >= L'A' && b <= L'Z') b = (wchar_t) (b - L'A' + L'a');
    return a == b;
}

static HRESULT STDMETHODCALLTYPE uia_text_range_FindText(
        void *This, BSTR text, BOOL backward, BOOL ignore_case, void **out) {
    nu_uia_text_range_t *range = (nu_uia_text_range_t *) This;
    nu_a11y_node_t *node;
    wchar_t *wide = NULL;
    int length = 0;
    int needle_len;
    int found = -1;
    int i;
    if (!out) return E_POINTER;
    *out = NULL;
    if (!text || !text[0]) return S_FALSE;
    needle_len = 0;
    while (needle_len < 4096 && text[needle_len]) needle_len++;
    AcquireSRWLockShared(&g_a11y_lock);
    node = a11y_find_path_locked(range->path);
    wide = uia_wide_alloc(node ? node->value : "", &length);
    if (wide && needle_len <= length) {
        if (backward) {
            int limit = uia_clamp_units(range->start, length);
            for (i = limit - needle_len; i >= 0; i--) {
                int k;
                int match = 1;
                for (k = 0; k < needle_len; k++) {
                    if (ignore_case ? !uia_wide_equal_nocase(wide[i + k], text[k])
                                    : wide[i + k] != text[k]) {
                        match = 0;
                        break;
                    }
                }
                if (match) { found = i; break; }
            }
        } else {
            int limit = uia_clamp_units(range->end, length);
            for (i = limit; i + needle_len <= length; i++) {
                int k;
                int match = 1;
                for (k = 0; k < needle_len; k++) {
                    if (ignore_case ? !uia_wide_equal_nocase(wide[i + k], text[k])
                                    : wide[i + k] != text[k]) {
                        match = 0;
                        break;
                    }
                }
                if (match) { found = i; break; }
            }
        }
    }
    free(wide);
    ReleaseSRWLockShared(&g_a11y_lock);
    if (found < 0) return S_FALSE;
    {
        nu_uia_text_range_t *result = uia_text_range_new(range->path, found,
                                                        found + needle_len);
        if (!result) return E_OUTOFMEMORY;
        *out = result;
    }
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE uia_text_range_GetAttributeValue(
        void *This, int attribute, VARIANT *out) {
    (void) This;
    (void) attribute;
    if (!out) return E_POINTER;
    memset(out, 0, sizeof(*out));
    out->vt = VT_EMPTY;
    return S_FALSE;
}

static HRESULT STDMETHODCALLTYPE uia_text_range_GetBoundingRectangles(
        void *This, SAFEARRAY **out) {
    nu_uia_text_range_t *range = (nu_uia_text_range_t *) This;
    nu_a11y_node_t *node;
    SAFEARRAY *array;
    int length = 0;
    int whole = 0;
    double rect[4];
    POINT origin;
    if (!out) return E_POINTER;
    *out = NULL;
    if (!g_safe_array_create_vector || !g_safe_array_put_element) return E_FAIL;
    AcquireSRWLockShared(&g_a11y_lock);
    node = a11y_find_path_locked(range->path);
    length = node ? utf8_text_utf16_length(node->value) : 0;
    whole = node && range->start <= 0 && range->end >= length;
    if (whole) {
        rect[0] = (double) node->x;
        rect[1] = (double) node->y;
        rect[2] = (double) node->w;
        rect[3] = (double) node->h;
    }
    ReleaseSRWLockShared(&g_a11y_lock);
    if (!whole) {
        array = g_safe_array_create_vector(VT_R8, 0, 0);
        if (!array) return E_OUTOFMEMORY;
        *out = array;
        return S_OK;
    }
    origin.x = (LONG) rect[0];
    origin.y = (LONG) rect[1];
    if (g_hwnd && ClientToScreen(g_hwnd, &origin)) {
        rect[0] = (double) origin.x;
        rect[1] = (double) origin.y;
    }
    array = g_safe_array_create_vector(VT_R8, 0, 4);
    if (!array) return E_OUTOFMEMORY;
    {
        LONG index = 0;
        int k;
        for (k = 0; k < 4; k++) {
            index = k;
            if (FAILED(g_safe_array_put_element(array, &index, &rect[k]))) {
                return E_FAIL;
            }
        }
    }
    *out = array;
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE uia_text_range_GetEnclosingElement(
        void *This, void **out) {
    nu_uia_text_range_t *range = (nu_uia_text_range_t *) This;
    nu_uia_t *provider;
    if (!out) return E_POINTER;
    *out = NULL;
    provider = uia_provider_for_path(range->path);
    if (!provider) return E_OUTOFMEMORY;
    *out = &provider->simple;
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE uia_text_range_GetText(
        void *This, int max_length, BSTR *out) {
    nu_uia_text_range_t *range = (nu_uia_text_range_t *) This;
    nu_a11y_node_t *node;
    char *slice = NULL;
    int length = 0;
    int start;
    int end;
    if (!out) return E_POINTER;
    *out = NULL;
    AcquireSRWLockShared(&g_a11y_lock);
    node = a11y_find_path_locked(range->path);
    length = node ? utf8_text_utf16_length(node->value) : 0;
    start = uia_clamp_units(range->start, length);
    end = uia_clamp_units(range->end, length);
    if (end < start) {
        int swap = start;
        start = end;
        end = swap;
    }
    if (max_length >= 0 && start + max_length < end) end = start + max_length;
    if (end > start) {
        slice = utf8_slice_utf16(node ? node->value : "", start, end);
        if (slice) *out = utf8_bstr(slice);
        free(slice);
    } else {
        *out = utf8_bstr("");
    }
    ReleaseSRWLockShared(&g_a11y_lock);
    return *out ? S_OK : E_OUTOFMEMORY;
}

static HRESULT STDMETHODCALLTYPE uia_text_range_Move(
        void *This, int unit, int count, int *out) {
    nu_uia_text_range_t *range = (nu_uia_text_range_t *) This;
    nu_a11y_node_t *node;
    wchar_t *wide = NULL;
    int length = 0;
    int start;
    int end;
    int moved = 0;
    AcquireSRWLockShared(&g_a11y_lock);
    node = a11y_find_path_locked(range->path);
    length = node ? utf8_text_utf16_length(node->value) : 0;
    start = uia_clamp_units(range->start, length);
    end = uia_clamp_units(range->end, length);
    if (unit == NU_UIA_TEXT_UNIT_DOCUMENT) {
        if (count > 0) {
            if (start != length || end != length) {
                start = length;
                end = length;
                moved = 1;
            }
        } else if (count < 0) {
            if (start != 0 || end != 0) {
                start = 0;
                end = 0;
                moved = -1;
            }
        }
    } else if (unit == NU_UIA_TEXT_UNIT_CHARACTER) {
        int next_start = uia_clamp_units(start + count, length);
        int next_end = uia_clamp_units(end + count, length);
        moved = next_start - start;
        start = next_start;
        end = next_end < start ? start : next_end;
    } else if (unit == NU_UIA_TEXT_UNIT_LINE) {
        int remaining;
        wide = uia_wide_alloc(node ? node->value : "", &length);
        if (wide) {
            remaining = count;
            while (remaining > 0) { start = uia_line_step(wide, length, start, 1); remaining--; }
            while (remaining < 0) { start = uia_line_step(wide, length, start, -1); remaining++; }
            remaining = count;
            while (remaining > 0) { end = uia_line_step(wide, length, end, 1); remaining--; }
            while (remaining < 0) { end = uia_line_step(wide, length, end, -1); remaining++; }
            moved = count;
            if (end < start) end = start;
        }
    } else {
        free(wide);
        ReleaseSRWLockShared(&g_a11y_lock);
        if (out) *out = 0;
        return E_INVALIDARG;
    }
    range->start = start;
    range->end = end;
    free(wide);
    ReleaseSRWLockShared(&g_a11y_lock);
    if (out) *out = moved;
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE uia_text_range_MoveEndpointByUnit(
        void *This, int endpoint, int unit, int count, int *out) {
    nu_uia_text_range_t *range = (nu_uia_text_range_t *) This;
    nu_a11y_node_t *node;
    wchar_t *wide = NULL;
    int length = 0;
    int *target;
    int original;
    int moved = 0;
    target = endpoint == NU_UIA_TEXT_ENDPOINT_END ? &range->end : &range->start;
    AcquireSRWLockShared(&g_a11y_lock);
    node = a11y_find_path_locked(range->path);
    length = node ? utf8_text_utf16_length(node->value) : 0;
    original = uia_clamp_units(*target, length);
    if (unit == NU_UIA_TEXT_UNIT_DOCUMENT) {
        if (count > 0) { *target = length; moved = original == length ? 0 : 1; }
        else if (count < 0) { *target = 0; moved = original == 0 ? 0 : -1; }
    } else if (unit == NU_UIA_TEXT_UNIT_CHARACTER) {
        *target = uia_clamp_units(original + count, length);
        moved = *target - original;
    } else if (unit == NU_UIA_TEXT_UNIT_LINE) {
        wide = uia_wide_alloc(node ? node->value : "", &length);
        if (wide) {
            int value = original;
            int remaining = count;
            while (remaining > 0) { value = uia_line_step(wide, length, value, 1); remaining--; }
            while (remaining < 0) { value = uia_line_step(wide, length, value, -1); remaining++; }
            *target = value;
            moved = value - original;
        }
    } else {
        free(wide);
        ReleaseSRWLockShared(&g_a11y_lock);
        if (out) *out = 0;
        return E_INVALIDARG;
    }
    free(wide);
    ReleaseSRWLockShared(&g_a11y_lock);
    if (out) *out = moved;
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE uia_text_range_MoveEndpointByRange(
        void *This, int endpoint, void *other, int other_endpoint) {
    nu_uia_text_range_t *range = (nu_uia_text_range_t *) This;
    nu_uia_text_range_t *peer = (nu_uia_text_range_t *) other;
    int value;
    if (!peer || strcmp(range->path, peer->path) != 0) return E_INVALIDARG;
    value = other_endpoint == NU_UIA_TEXT_ENDPOINT_END ? peer->end : peer->start;
    if (endpoint == NU_UIA_TEXT_ENDPOINT_END) range->end = value;
    else range->start = value;
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE uia_text_range_Select(void *This) {
    nu_uia_text_range_t *range = (nu_uia_text_range_t *) This;
    nu_a11y_node_t *node;
    int length = 0;
    int start;
    int end;
    int byte_start;
    int byte_end;
    char path[256];
    AcquireSRWLockExclusive(&g_a11y_lock);
    node = a11y_find_path_locked(range->path);
    length = node ? utf8_text_utf16_length(node->value) : 0;
    start = uia_clamp_units(range->start, length);
    end = uia_clamp_units(range->end, length);
    if (end < start) {
        int swap = start;
        start = end;
        end = swap;
    }
    byte_start = node ? utf16_units_to_utf8_bytes(node->value, start) : 0;
    byte_end = node ? utf16_units_to_utf8_bytes(node->value, end) : 0;
    snprintf(g_a11y_sel_path, sizeof(g_a11y_sel_path), "%s", range->path);
    g_a11y_sel_anchor = start;
    g_a11y_sel_caret = end;
    g_a11y_sel_active = 1;
    snprintf(path, sizeof(path), "%s", range->path);
    ReleaseSRWLockExclusive(&g_a11y_lock);
    event_push_selection(nui_focus_window_id(), path, byte_start, byte_end);
    uia_raise_selection_event(path);
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE uia_text_range_AddToSelection(void *This) {
    return uia_text_range_Select(This);
}

static HRESULT STDMETHODCALLTYPE uia_text_range_RemoveFromSelection(void *This) {
    nu_uia_text_range_t *range = (nu_uia_text_range_t *) This;
    int byte_start;
    int byte_end;
    char path[256];
    AcquireSRWLockExclusive(&g_a11y_lock);
    snprintf(path, sizeof(path), "%s", range->path);
    if (g_a11y_sel_active && strcmp(g_a11y_sel_path, range->path) == 0) {
        g_a11y_sel_active = 0;
        byte_start = g_a11y_sel_caret;
        byte_end = g_a11y_sel_caret;
    } else {
        byte_start = 0;
        byte_end = 0;
    }
    ReleaseSRWLockExclusive(&g_a11y_lock);
    event_push_selection(nui_focus_window_id(), path, byte_start, byte_end);
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE uia_text_range_ScrollIntoView(void *This, BOOL align) {
    (void) This;
    (void) align;
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE uia_text_range_GetChildren(void *This, SAFEARRAY **out) {
    (void) This;
    if (!out) return E_POINTER;
    *out = NULL;
    if (!g_safe_array_create_vector) return E_FAIL;
    *out = g_safe_array_create_vector(VT_UNKNOWN, 0, 0);
    return *out ? S_OK : E_OUTOFMEMORY;
}

// ---- Text provider ----------------------------------------------------------

// SafeArrayPutElement faults (AV inside oleaut32) for VT_UNKNOWN arrays on this
// Windows build, so unknown-element arrays are filled via SafeArrayAccessData.
// The array then owns exactly one reference to each element: SafeArrayDestroy
// releases it, and we must not Release the creation ref separately.
static HRESULT uia_safe_array_put_unknown(SAFEARRAY *array, LONG index, void *iface) {
    IUnknown **slots = NULL;
    HRESULT hr;
    if (!array) return E_POINTER;
    if (!g_safe_array_access_data || !g_safe_array_unaccess_data) return E_FAIL;
    hr = g_safe_array_access_data(array, (void **) &slots);
    if (FAILED(hr)) return hr;
    slots[index] = (IUnknown *) iface;
    g_safe_array_unaccess_data(array);
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE uia_text_GetSelection(void *This, SAFEARRAY **out) {
    nu_uia_t *object = UIA_FROM_THIS(text);
    SAFEARRAY *array;
    int count = 0;
    int start = 0;
    int end = 0;
    if (!out) return E_POINTER;
    *out = NULL;
    if (!g_safe_array_create_vector) return E_FAIL;
    AcquireSRWLockShared(&g_a11y_lock);
    if (g_a11y_sel_active && strcmp(g_a11y_sel_path, object->path) == 0) {
        count = 1;
        start = g_a11y_sel_anchor;
        end = g_a11y_sel_caret;
        if (end < start) {
            int swap = start;
            start = end;
            end = swap;
        }
    }
    ReleaseSRWLockShared(&g_a11y_lock);
    array = g_safe_array_create_vector(VT_UNKNOWN, 0, count);
    if (!array) return E_OUTOFMEMORY;
    if (count == 1) {
        nu_uia_text_range_t *range = uia_text_range_new(object->path, start, end);
        LONG index = 0;
        void *iface;
        if (!range) return E_OUTOFMEMORY;
        iface = (void *) range;
        // The array takes ownership of the single creation reference; it is
        // released when the array is destroyed (see uia_safe_array_put_unknown).
        if (FAILED(uia_safe_array_put_unknown(array, index, iface))) {
            uia_text_range_Release(range);
            return E_FAIL;
        }
    }
    *out = array;
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE uia_text_GetVisibleRanges(void *This, SAFEARRAY **out) {
    nu_uia_t *object = UIA_FROM_THIS(text);
    SAFEARRAY *array;
    nu_uia_text_range_t *range;
    int length;
    LONG index = 0;
    void *iface;
    if (!out) return E_POINTER;
    *out = NULL;
    if (!g_safe_array_create_vector) return E_FAIL;
    AcquireSRWLockShared(&g_a11y_lock);
    length = uia_range_text_len_locked(object->path);
    ReleaseSRWLockShared(&g_a11y_lock);
    array = g_safe_array_create_vector(VT_UNKNOWN, 0, 1);
    if (!array) return E_OUTOFMEMORY;
    range = uia_text_range_new(object->path, 0, length);
    if (!range) return E_OUTOFMEMORY;
    iface = (void *) range;
    if (FAILED(uia_safe_array_put_unknown(array, index, iface))) {
        uia_text_range_Release(range);
        return E_FAIL;
    }
    *out = array;
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE uia_text_RangeFromChild(
        void *This, void *child, void **out) {
    nu_uia_t *object = UIA_FROM_THIS(text);
    nu_uia_text_range_t *range;
    int length;
    (void) child;
    if (!out) return E_POINTER;
    *out = NULL;
    AcquireSRWLockShared(&g_a11y_lock);
    length = uia_range_text_len_locked(object->path);
    ReleaseSRWLockShared(&g_a11y_lock);
    range = uia_text_range_new(object->path, 0, length);
    if (!range) return E_OUTOFMEMORY;
    *out = range;
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE uia_text_RangeFromPoint(
        void *This, nu_uia_point_t point, void **out) {
    nu_uia_t *object = UIA_FROM_THIS(text);
    nu_uia_text_range_t *range;
    int length;
    (void) point;
    if (!out) return E_POINTER;
    *out = NULL;
    AcquireSRWLockShared(&g_a11y_lock);
    length = uia_range_text_len_locked(object->path);
    ReleaseSRWLockShared(&g_a11y_lock);
    range = uia_text_range_new(object->path, 0, length);
    if (!range) return E_OUTOFMEMORY;
    *out = range;
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE uia_text_get_DocumentRange(void *This, void **out) {
    nu_uia_t *object = UIA_FROM_THIS(text);
    nu_uia_text_range_t *range;
    int length;
    if (!out) return E_POINTER;
    *out = NULL;
    AcquireSRWLockShared(&g_a11y_lock);
    length = uia_range_text_len_locked(object->path);
    ReleaseSRWLockShared(&g_a11y_lock);
    range = uia_text_range_new(object->path, 0, length);
    if (!range) return E_OUTOFMEMORY;
    *out = range;
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE uia_text_get_SupportedTextSelection(void *This, int *out) {
    (void) This;
    if (!out) return E_POINTER;
    *out = NU_UIA_TEXT_SELECTION_SINGLE;
    return S_OK;
}

static void uia_raise_selection_event(const char *path) {
    nu_uia_t *provider;
    if (!g_uia_loaded || !g_uia_raise_automation_event || !path || !path[0]) return;
    provider = uia_event_provider_for_path(path);
    if (!provider) return;
    g_uia_raise_automation_event((void *) &provider->simple,
                                 NU_UIA_EVENT_TEXT_SELECTION_CHANGED);
    uia_release_object(provider);
}

static void uia_raise_text_changed_event(const char *path) {
    nu_uia_t *provider;
    if (!g_uia_loaded || !g_uia_raise_automation_event || !path || !path[0]) return;
    provider = uia_event_provider_for_path(path);
    if (!provider) return;
    g_uia_raise_automation_event((void *) &provider->simple,
                                 NU_UIA_EVENT_TEXT_CHANGED);
    uia_release_object(provider);
}

// Diff the previous and current a11y trees so StructureChanged and
// PropertyChanged are only raised for real changes, then raise them outside
// the a11y lock.
#define NU_UIA_PENDING_MAX 24
#define NU_UIA_PEND_NAME 1
#define NU_UIA_PEND_VALUE 2
#define NU_UIA_PEND_TOGGLE 3
#define NU_UIA_PEND_RANGE 4
#define NU_UIA_PEND_TEXT_CHANGED 5

typedef struct {
    int kind;
    char path[256];
    char old_text[512];
    char new_text[512];
    int old_int;
    int new_int;
} nu_uia_pending_t;

static nu_uia_pending_t g_uia_pending[NU_UIA_PENDING_MAX];
static int g_uia_pending_count;

static void uia_pending_reset(void) {
    g_uia_pending_count = 0;
}

static void uia_pending_add(int kind, const char *path, const char *before,
                            const char *after, int before_int, int after_int) {
    nu_uia_pending_t *entry;
    if (g_uia_pending_count >= NU_UIA_PENDING_MAX) return;
    entry = &g_uia_pending[g_uia_pending_count++];
    memset(entry, 0, sizeof(*entry));
    entry->kind = kind;
    snprintf(entry->path, sizeof(entry->path), "%s", path ? path : "");
    snprintf(entry->old_text, sizeof(entry->old_text), "%s", before ? before : "");
    snprintf(entry->new_text, sizeof(entry->new_text), "%s", after ? after : "");
    entry->old_int = before_int;
    entry->new_int = after_int;
}

static void uia_diff_walk(const nu_a11y_node_t *before, const nu_a11y_node_t *after,
                          int *structure_changed) {
    int i;
    if (!before || !after) return;
    if (before->child_count != after->child_count) *structure_changed = 1;
    if (uia_str_differs(before->role, after->role)) *structure_changed = 1;
    if (uia_str_differs(before->path, after->path)) *structure_changed = 1;
    if (uia_str_differs(before->label, after->label)) {
        uia_pending_add(NU_UIA_PEND_NAME, after->path, before->label,
                        after->label, 0, 0);
    }
    if (uia_str_differs(before->value, after->value)) {
        if (uia_supports_text_node(after)) {
            uia_pending_add(NU_UIA_PEND_TEXT_CHANGED, after->path, NULL, NULL, 0, 0);
            uia_pending_add(NU_UIA_PEND_VALUE, after->path, before->value,
                            after->value, 0, 0);
        } else if (uia_supports_range_value_node(after)) {
            uia_pending_add(NU_UIA_PEND_RANGE, after->path, NULL, NULL,
                            atoi(before->value ? before->value : "0"),
                            atoi(after->value ? after->value : "0"));
        } else {
            uia_pending_add(NU_UIA_PEND_VALUE, after->path, before->value,
                            after->value, 0, 0);
        }
    }
    if (before->checked != after->checked) {
        uia_pending_add(NU_UIA_PEND_TOGGLE, after->path, NULL, NULL,
                        before->checked, after->checked);
    }
    for (i = 0; i < before->child_count && i < after->child_count; i++) {
        uia_diff_walk(&before->children[i], &after->children[i], structure_changed);
    }
}

static void uia_raise_pending(void) {
    int i;
    if (!g_uia_loaded) return;
    for (i = 0; i < g_uia_pending_count; i++) {
        nu_uia_pending_t *entry = &g_uia_pending[i];
        nu_uia_t *provider;
        if (!entry->path[0]) continue;
        if (entry->kind == NU_UIA_PEND_TEXT_CHANGED) {
            uia_raise_text_changed_event(entry->path);
            continue;
        }
        if (!g_uia_raise_property_changed) continue;
        provider = uia_event_provider_for_path(entry->path);
        if (!provider) continue;
        if (entry->kind == NU_UIA_PEND_NAME || entry->kind == NU_UIA_PEND_VALUE) {
            VARIANT before;
            VARIANT after;
            int property = entry->kind == NU_UIA_PEND_NAME
                               ? NU_UIA_PROP_NAME : NU_UIA_PROP_VALUE_VALUE;
            uia_variant_bstr(&before, entry->old_text);
            uia_variant_bstr(&after, entry->new_text);
            g_uia_raise_property_changed((void *) &provider->simple, property,
                                         before, after);
            uia_variant_clear(&before);
            uia_variant_clear(&after);
        } else if (entry->kind == NU_UIA_PEND_TOGGLE) {
            VARIANT before;
            VARIANT after;
            uia_variant_i4(&before, entry->old_int);
            uia_variant_i4(&after, entry->new_int);
            g_uia_raise_property_changed((void *) &provider->simple,
                                         NU_UIA_PROP_TOGGLE_STATE, before, after);
        } else if (entry->kind == NU_UIA_PEND_RANGE) {
            VARIANT before;
            VARIANT after;
            uia_variant_r8(&before, (double) entry->old_int);
            uia_variant_r8(&after, (double) entry->new_int);
            g_uia_raise_property_changed((void *) &provider->simple,
                                         NU_UIA_PROP_RANGE_VALUE_VALUE, before, after);
        }
        uia_release_object(provider);
    }
}

static nu_uia_toggle_vtbl_t g_uia_toggle_vtbl = {
    uia_toggle_QueryInterface,
    uia_toggle_AddRef,
    uia_toggle_Release,
    uia_toggle_Toggle,
    uia_toggle_get_ToggleState,
};

static nu_uia_range_value_vtbl_t g_uia_range_value_vtbl = {
    uia_range_value_QueryInterface,
    uia_range_value_AddRef,
    uia_range_value_Release,
    uia_range_value_SetValue,
    uia_range_value_get_Value,
    uia_range_value_get_IsReadOnly,
    uia_range_value_get_Maximum,
    uia_range_value_get_Minimum,
    uia_range_value_get_LargeChange,
    uia_range_value_get_SmallChange,
};

static nu_uia_text_vtbl_t g_uia_text_vtbl = {
    uia_text_QueryInterface,
    uia_text_AddRef,
    uia_text_Release,
    uia_text_GetSelection,
    uia_text_GetVisibleRanges,
    uia_text_RangeFromChild,
    uia_text_RangeFromPoint,
    uia_text_get_DocumentRange,
    uia_text_get_SupportedTextSelection,
};

static nu_uia_text_range_vtbl_t g_uia_text_range_vtbl = {
    uia_text_range_QueryInterface,
    uia_text_range_AddRef,
    uia_text_range_Release,
    uia_text_range_Clone,
    uia_text_range_Compare,
    uia_text_range_CompareEndpoints,
    uia_text_range_ExpandToEnclosingUnit,
    uia_text_range_FindAttribute,
    uia_text_range_FindText,
    uia_text_range_GetAttributeValue,
    uia_text_range_GetBoundingRectangles,
    uia_text_range_GetEnclosingElement,
    uia_text_range_GetText,
    uia_text_range_Move,
    uia_text_range_MoveEndpointByUnit,
    uia_text_range_MoveEndpointByRange,
    uia_text_range_Select,
    uia_text_range_AddToSelection,
    uia_text_range_RemoveFromSelection,
    uia_text_range_ScrollIntoView,
    uia_text_range_GetChildren,
};

static nu_uia_text_range_t *uia_text_range_new(const char *path, int start, int end) {
    nu_uia_text_range_t *range = (nu_uia_text_range_t *) calloc(1, sizeof(*range));
    if (!range) return NULL;
    range->lpVtbl = &g_uia_text_range_vtbl;
    range->refs = 1;
    range->path = dup_string(path ? path : "");
    if (!range->path) {
        free(range);
        return NULL;
    }
    if (start < 0) start = 0;
    if (end < start) end = start;
    range->start = start;
    range->end = end;
    return range;
}

static nu_uia_simple_vtbl_t g_uia_simple_vtbl = {
    uia_simple_QueryInterface,
    uia_simple_AddRef,
    uia_simple_Release,
    uia_simple_get_ProviderOptions,
    uia_simple_GetPatternProvider,
    uia_simple_GetPropertyValue,
    uia_simple_get_HostRawElementProvider,
};

static nu_uia_fragment_vtbl_t g_uia_fragment_vtbl = {
    uia_fragment_QueryInterface,
    uia_fragment_AddRef,
    uia_fragment_Release,
    uia_fragment_Navigate,
    uia_fragment_GetRuntimeId,
    uia_fragment_get_BoundingRectangle,
    uia_fragment_GetEmbeddedFragmentRoots,
    uia_fragment_SetFocus,
    uia_fragment_get_FragmentRoot,
};

static nu_uia_fragment_root_vtbl_t g_uia_fragment_root_vtbl = {
    uia_fragment_root_QueryInterface,
    uia_fragment_root_AddRef,
    uia_fragment_root_Release,
    uia_fragment_root_ElementProviderFromPoint,
    uia_fragment_root_GetFocus,
};

static nu_uia_invoke_vtbl_t g_uia_invoke_vtbl = {
    uia_invoke_QueryInterface,
    uia_invoke_AddRef,
    uia_invoke_Release,
    uia_invoke_Invoke,
};

static nu_uia_value_vtbl_t g_uia_value_vtbl = {
    uia_value_QueryInterface,
    uia_value_AddRef,
    uia_value_Release,
    uia_value_SetValue,
    uia_value_get_Value,
    uia_value_get_IsReadOnly,
};

static void uia_set_vtables(nu_uia_t *object, int is_root) {
    object->simple.lpVtbl = &g_uia_simple_vtbl;
    object->fragment.lpVtbl = &g_uia_fragment_vtbl;
    object->fragment_root.lpVtbl = &g_uia_fragment_root_vtbl;
    object->invoke.lpVtbl = &g_uia_invoke_vtbl;
    object->value.lpVtbl = &g_uia_value_vtbl;
    object->toggle.lpVtbl = &g_uia_toggle_vtbl;
    object->range_value.lpVtbl = &g_uia_range_value_vtbl;
    object->text.lpVtbl = &g_uia_text_vtbl;
    object->is_root = is_root;
}

static nu_uia_t *uia_provider_for_path(const char *path) {
    nu_uia_t *object;
    if (!path) return NULL;
    if (strcmp(path, "0") == 0) {
        uia_ensure_root();
        InterlockedIncrement(&g_root_uia.refs);
        return &g_root_uia;
    }
    object = uia_alloc_provider(path);
    if (object) uia_set_vtables(object, 0);
    return object;
}

// UIA keeps a weak reference to the sender passed to UiaRaiseAutomationEvent
// until the event has been dispatched. Ephemeral child providers were freed
// immediately after the call, so clients such as NVDA never received focus,
// selection, text-change, or property events. Keep one bounded cache-owned
// reference per event sender path, and give callers their own reference.
#define NU_UIA_EVENT_CACHE_MAX 64

typedef struct nu_uia_event_entry {
    char path[256];
    nu_uia_t *object;
    unsigned long stamp;
} nu_uia_event_entry_t;

static nu_uia_event_entry_t g_uia_event_cache[NU_UIA_EVENT_CACHE_MAX];
static int g_uia_event_cache_count;
static unsigned long g_uia_event_cache_stamp;
static SRWLOCK g_uia_event_cache_lock = SRWLOCK_INIT;

static nu_uia_t *uia_event_provider_for_path(const char *path) {
    nu_uia_t *object;
    int i;
    int slot;
    if (!path || !path[0]) return NULL;
    if (strcmp(path, "0") == 0) return uia_provider_for_path(path);
    AcquireSRWLockExclusive(&g_uia_event_cache_lock);
    for (i = 0; i < g_uia_event_cache_count; i++) {
        if (strcmp(g_uia_event_cache[i].path, path) == 0) {
            object = g_uia_event_cache[i].object;
            g_uia_event_cache[i].stamp = ++g_uia_event_cache_stamp;
            InterlockedIncrement(&object->refs);
            ReleaseSRWLockExclusive(&g_uia_event_cache_lock);
            return object;
        }
    }
    if (g_uia_event_cache_count < NU_UIA_EVENT_CACHE_MAX) {
        slot = g_uia_event_cache_count++;
    } else {
        slot = 0;
        for (i = 1; i < NU_UIA_EVENT_CACHE_MAX; i++) {
            if (g_uia_event_cache[i].stamp < g_uia_event_cache[slot].stamp)
                slot = i;
        }
        uia_release_object(g_uia_event_cache[slot].object);
        g_uia_event_cache[slot].object = NULL;
        g_uia_event_cache[slot].path[0] = '\0';
    }
    object = uia_provider_for_path(path);
    if (!object) {
        g_uia_event_cache[slot].object = NULL;
        g_uia_event_cache[slot].path[0] = '\0';
        if (slot == g_uia_event_cache_count - 1) g_uia_event_cache_count--;
        ReleaseSRWLockExclusive(&g_uia_event_cache_lock);
        return NULL;
    }
    InterlockedIncrement(&object->refs);
    snprintf(g_uia_event_cache[slot].path,
             sizeof(g_uia_event_cache[slot].path), "%s", path);
    g_uia_event_cache[slot].object = object;
    g_uia_event_cache[slot].stamp = ++g_uia_event_cache_stamp;
    ReleaseSRWLockExclusive(&g_uia_event_cache_lock);
    return object;
}

static LRESULT a11y_uia_getobject(WPARAM wparam, LPARAM lparam) {
    uia_load_modules();
    uia_ensure_root();
    if (!g_uia_return_raw_element_provider || !g_a11y_tree_valid || !g_hwnd) return 0;
    return g_uia_return_raw_element_provider(g_hwnd, wparam, lparam,
                                             (void *) &g_root_uia.simple);
}

static void uia_notify_structure_changed(void) {
    int structure_changed = 0;
    if (!g_uia_loaded || !g_uia_root_initialized || !g_uia_raise_structure_changed ||
        !g_a11y_tree_valid || !g_a11y_prev_valid) {
        return;
    }
    AcquireSRWLockShared(&g_a11y_lock);
    uia_pending_reset();
    uia_diff_walk(&g_a11y_prev_tree, &g_a11y_tree, &structure_changed);
    ReleaseSRWLockShared(&g_a11y_lock);
    if (getenv("NAXUI_TRACE_UIA")) {
        fprintf(stderr, "native: uia diff structure_changed=%d pending=%d\n",
                structure_changed, g_uia_pending_count);
        fflush(stderr);
    }
    if (structure_changed) {
        if (getenv("NAXUI_TRACE_UIA")) {
            fprintf(stderr, "native: uia raising StructureChanged (root)\n");
            fflush(stderr);
        }
        {
            HRESULT hr = g_uia_raise_structure_changed(
                (void *) &g_root_uia.simple,
                NU_UIA_STRUCTURE_CHILDREN_INVALIDATED, NULL, 0);
            if (getenv("NAXUI_TRACE_UIA")) {
                fprintf(stderr, "native: uia StructureChanged hr=0x%08lx\n",
                        (unsigned long) hr);
                fflush(stderr);
            }
        }
    }
    uia_raise_pending();
}

static LRESULT a11y_getobject(WPARAM wparam) {
    acc_load_modules();
    a11y_ensure_root();
    if (!g_a11y_tree_valid || !g_lresult_from_object) return 0;
    return g_lresult_from_object(&NU_IID_IAccessible, wparam,
                                 (IUnknown *) &g_root_acc.acc);
}

static IAccessibleVtbl g_acc_vtbl = {
    acc_QueryInterface,
    acc_AddRef,
    acc_Release,
    acc_GetTypeInfoCount,
    acc_GetTypeInfo,
    acc_GetIDsOfNames,
    acc_Invoke,
    acc_getParent,
    acc_getChildCount,
    acc_getChild,
    acc_getName,
    acc_getValue,
    acc_getDescription,
    acc_getRole,
    acc_getState,
    acc_getHelp,
    acc_getHelpTopic,
    acc_getKeyboardShortcut,
    acc_getFocus,
    acc_getSelection,
    acc_getDefaultAction,
    acc_select,
    acc_location,
    acc_navigate,
    acc_hitTest,
    acc_doDefaultAction,
    acc_putName,
    acc_putValue,
};

static void paint_dib_to_dc(HDC dc, int width, int height) {
    if (!dc || !g_back.dc || !g_back.bits) return;
    if (g_back.width < 1 || g_back.height < 1) return;
    int copy_w = g_back.width < width ? g_back.width : width;
    int copy_h = g_back.height < height ? g_back.height : height;
    if (copy_w < 1 || copy_h < 1) return;
    BitBlt(dc, 0, 0, copy_w, copy_h, g_back.dc, 0, 0, SRCCOPY);
}

static LRESULT CALLBACK naxui_wnd_proc(HWND hwnd, UINT message,
                                       WPARAM wparam, LPARAM lparam) {
    nu_win32_window_t *window;
    int window_id;
    if (message == WM_NCCREATE) {
        CREATESTRUCTW *create = (CREATESTRUCTW *) lparam;
        window_id = (int) (intptr_t) create->lpCreateParams;
        if (window_id < 0 || window_id >= NU_MAX_WINDOWS) {
            return FALSE;
        }
        window = &g_windows[window_id];
        window->id = window_id;
        window->used = 1;
        window->hwnd = hwnd;
        g_active_window = window_id;
        g_focus_window = window_id;
    } else {
        window = nui_window_for_hwnd(hwnd);
        if (!window) return DefWindowProcW(hwnd, message, wparam, lparam);
        window_id = window->id;
        g_active_window = window_id;
    }
    switch (message) {
        case WM_GETMINMAXINFO: {
            MINMAXINFO *info = (MINMAXINFO *) lparam;
            DWORD style = (DWORD) GetWindowLongPtrW(hwnd, GWL_STYLE);
            RECT minimum;
            DefWindowProcW(hwnd, WM_GETMINMAXINFO, wparam, lparam);
            if (info) {
                minimum.left = 0;
                minimum.top = 0;
                minimum.right = 240;
                minimum.bottom = 200;
                AdjustWindowRectEx(&minimum, style, FALSE, 0);
                info->ptMinTrackSize.x = minimum.right - minimum.left;
                info->ptMinTrackSize.y = minimum.bottom - minimum.top;
            }
            return 0;
        }
        case WM_SIZE: {
            int width = (int) LOWORD(lparam);
            int height = (int) HIWORD(lparam);
            if (width < 1 || height < 1) {
                window->width = width;
                window->height = height;
                return 0;
            }
            window->width = width;
            window->height = height;
            dib_resize(&window->back, width, height);
            clip_reset();
            event_push_resize(window_id, width, height);
            InvalidateRect(hwnd, NULL, FALSE);
            return 0;
        }
        case WM_PAINT: {
            PAINTSTRUCT paint;
            HDC dc = BeginPaint(hwnd, &paint);
            RECT client;
            if (GetClientRect(hwnd, &client)) {
                if (window->backend_d3d && window->d3d.ready) {
                    d3d_present(rect_width(&client), rect_height(&client));
                } else {
                    paint_dib_to_dc(dc, rect_width(&client), rect_height(&client));
                }
            }
            EndPaint(hwnd, &paint);
            return 0;
        }
        case WM_ERASEBKGND:
            return 1;
        case WM_SETFOCUS:
            g_focus_window = window_id;
            g_active_window = window_id;
            event_push_redraw(window_id);
            return 0;
        case WM_ACTIVATE:
            if (LOWORD(wparam) != WA_INACTIVE) {
                g_focus_window = window_id;
                g_active_window = window_id;
                event_push_redraw(window_id);
            } else {
                event_push_pointer_blur(window_id);
            }
            return DefWindowProcW(hwnd, message, wparam, lparam);
        case WM_ACTIVATEAPP:
            if (wparam) {
                InvalidateRect(hwnd, NULL, FALSE);
                event_push_redraw(window_id);
            }
            return DefWindowProcW(hwnd, message, wparam, lparam);
        case WM_SHOWWINDOW:
            if (wparam) {
                InvalidateRect(hwnd, NULL, FALSE);
                event_push_redraw(window_id);
            }
            return DefWindowProcW(hwnd, message, wparam, lparam);
        case WM_LBUTTONDOWN:
            SetFocus(hwnd);
            g_focus_window = window_id;
            event_push_click(window_id, GET_X_LPARAM(lparam),
                             GET_Y_LPARAM(lparam));
            return 0;
        case WM_MOUSEMOVE:
            event_push_pointer_move(window_id, GET_X_LPARAM(lparam),
                                    GET_Y_LPARAM(lparam));
            if (wparam & MK_LBUTTON) {
                event_push_drag(window_id, GET_X_LPARAM(lparam),
                                GET_Y_LPARAM(lparam));
            }
            if (!window->mouse_tracking) {
                TRACKMOUSEEVENT tracking;
                memset(&tracking, 0, sizeof(tracking));
                tracking.cbSize = sizeof(tracking);
                tracking.dwFlags = TME_LEAVE;
                tracking.hwndTrack = hwnd;
                if (TrackMouseEvent(&tracking)) window->mouse_tracking = 1;
            }
            return 0;
        case WM_MOUSELEAVE:
            window->mouse_tracking = 0;
            event_push_pointer_leave(window_id);
            return 0;
        case WM_LBUTTONUP:
            event_push_drag_end(window_id);
            return 0;
        case WM_RBUTTONUP:
            (void) nui_show_context_menu(GET_X_LPARAM(lparam),
                                         GET_Y_LPARAM(lparam));
            return 0;
        case WM_COMMAND:
            if (nui_dispatch_desktop_command((int) LOWORD(wparam))) return 0;
            return DefWindowProcW(hwnd, message, wparam, lparam);
        case WM_HOTKEY:
            event_push_desktop(window_id, (int) wparam, 2);
            return 0;
        case WM_MOUSEWHEEL: {
            POINT point;
            point.x = GET_X_LPARAM(lparam);
            point.y = GET_Y_LPARAM(lparam);
            ScreenToClient(hwnd, &point);
            int delta = (int) (short) HIWORD(wparam);
            int steps = delta / WHEEL_DELTA;
            if (steps == 0 && delta != 0) steps = delta > 0 ? 1 : -1;
            if (GET_KEYSTATE_WPARAM(wparam) & MK_SHIFT)
                event_push_scroll(window_id, point.x, point.y, 0, steps);
            else
                event_push_scroll(window_id, point.x, point.y, steps, 0);
            return 0;
        }
        case WM_MOUSEHWHEEL: {
            POINT point;
            point.x = GET_X_LPARAM(lparam);
            point.y = GET_Y_LPARAM(lparam);
            ScreenToClient(hwnd, &point);
            int delta = (int) (short) HIWORD(wparam);
            int steps = delta / WHEEL_DELTA;
            if (steps == 0 && delta != 0) steps = delta > 0 ? 1 : -1;
            event_push_scroll(window_id, point.x, point.y, 0, steps);
            return 0;
        }
        case WM_KEYDOWN: {
            int ctrl = (GetKeyState(VK_CONTROL) & 0x8000) ? 1 : 0;
            int repeat = (lparam & 0x40000000) ? 1 : 0;
            event_key_token_clear(window_id, (int) wparam);
            if (ctrl) {
                if (wparam == 'A') {
                    event_push_physical_key_down(window_id, (int) wparam,
                                                 1010, repeat);
                    return 0;
                }
                if (wparam == 'C') {
                    event_push_physical_key_down(window_id, (int) wparam,
                                                 1020, repeat);
                    return 0;
                }
                if (wparam == 'X') {
                    event_push_physical_key_down(window_id, (int) wparam,
                                                 1021, repeat);
                    return 0;
                }
                if (wparam == 'V') {
                    event_push_physical_key_down(window_id, (int) wparam,
                                                 1022, repeat);
                    return 0;
                }
            }
            switch (wparam) {
                case VK_BACK:
                    event_push_physical_key_down(window_id, (int) wparam, 8,
                                                 repeat);
                    return 0;
                case VK_TAB:
                    event_push_physical_key_down(window_id, (int) wparam, 9,
                                                 repeat);
                    return 0;
                case VK_RETURN:
                    event_push_physical_key_down(window_id, (int) wparam, 13,
                                                 repeat);
                    return 0;
                case VK_SPACE:
                    event_push_physical_key_down(window_id, (int) wparam, 32,
                                                 repeat);
                    return 0;
                case VK_ESCAPE:
                    event_push_physical_key_down(window_id, (int) wparam, 27,
                                                 repeat);
                    return 0;
                case VK_LEFT:
                    event_push_physical_key_down(window_id, (int) wparam,
                                                 1001, repeat);
                    return 0;
                case VK_RIGHT:
                    event_push_physical_key_down(window_id, (int) wparam,
                                                 1002, repeat);
                    return 0;
                case VK_HOME:
                    event_push_physical_key_down(window_id, (int) wparam,
                                                 1003, repeat);
                    return 0;
                case VK_END:
                    event_push_physical_key_down(window_id, (int) wparam,
                                                 1004, repeat);
                    return 0;
                case VK_UP:
                    event_push_physical_key_down(window_id, (int) wparam,
                                                 1005, repeat);
                    return 0;
                case VK_DOWN:
                    event_push_physical_key_down(window_id, (int) wparam,
                                                 1006, repeat);
                    return 0;
                case VK_PRIOR:
                    event_push_physical_key_down(window_id, (int) wparam,
                                                 1008, repeat);
                    return 0;
                case VK_NEXT:
                    event_push_physical_key_down(window_id, (int) wparam,
                                                 1009, repeat);
                    return 0;
                case VK_DELETE:
                    event_push_physical_key_down(window_id, (int) wparam,
                                                 1007, repeat);
                    return 0;
                default: return 0;
            }
        }
        case WM_KEYUP:
            event_push_key_up(window_id, (int) wparam);
            return 0;
        case WM_GETOBJECT: {
            LRESULT result;
            if ((LONG) lparam == OBJID_CLIENT) {
                result = a11y_getobject(wparam);
                if (result) return result;
            } else if ((LONG) lparam == NU_UIA_ROOT_OBJECT_ID) {
                result = a11y_uia_getobject(wparam, lparam);
                if (result) return result;
            }
            return DefWindowProcW(hwnd, message, wparam, lparam);
        }
        case WM_IME_STARTCOMPOSITION:
            imm_load();
            preedit_clear();
            g_preedit_active = 1;
            event_push_preedit(window_id);
            return 0;
        case WM_IME_COMPOSITION:
            ime_handle_composition(hwnd, lparam);
            return 0;
        case WM_IME_ENDCOMPOSITION:
            preedit_clear();
            event_push_preedit(window_id);
            return 0;
        case WM_IME_CHAR:
            return 0;
        case WM_COPYDATA: {
            const COPYDATASTRUCT *copy = (const COPYDATASTRUCT *) lparam;
            if (!g_test_hooks || !copy || !copy->lpData) {
                return DefWindowProcW(hwnd, message, wparam, lparam);
            }
            if (copy->dwData == NAXUI_TEST_HOOK_PREEDIT) {
                test_hook_preedit((const unsigned char *) copy->lpData, copy->cbData);
                return 0;
            }
            if (copy->dwData == NAXUI_TEST_HOOK_COMMIT) {
                test_hook_commit((const unsigned char *) copy->lpData, copy->cbData);
                return 0;
            }
            return DefWindowProcW(hwnd, message, wparam, lparam);
        }
        case WM_CHAR: {
            wchar_t ch = (wchar_t) wparam;
            if (g_suppress_wm_chars > 0) {
                if ((LONG) (GetTickCount() - g_suppress_wm_chars_deadline) <= 0) {
                    g_suppress_wm_chars--;
                    return 0;
                }
                g_suppress_wm_chars = 0;
            }
            if (ch >= 0xd800 && ch <= 0xdbff) {
                g_pending_high_surrogate = ch;
                g_has_pending_high_surrogate = 1;
                return 0;
            }
            if (ch >= 0xdc00 && ch <= 0xdfff &&
                g_has_pending_high_surrogate) {
                wchar_t pair[3];
                pair[0] = g_pending_high_surrogate;
                pair[1] = ch;
                pair[2] = 0;
                g_has_pending_high_surrogate = 0;
                event_push_text_w(window_id, pair);
                return 0;
            }
            g_has_pending_high_surrogate = 0;
            if (ch >= 0x20 && ch != 0x7f && ch != 0) {
                wchar_t single[2];
                single[0] = ch;
                single[1] = 0;
                event_push_text_w(window_id, single);
            }
            return 0;
        }
        case WM_CLOSE:
            if (g_tray_icon_added && nu_window_count() <= 1) {
                ShowWindow(hwnd, SW_HIDE);
                printf("[NaxUI] Win32 tray kept last window alive: id=%d hidden\n",
                       window_id);
                fflush(stdout);
                return 0;
            }
            event_push_close(window_id);
            return 0;
        case WM_DESTROY:
            if (!window->destroying) event_push_close(window_id);
            window->hwnd = NULL;
            if (g_focus_window == window_id) g_focus_window = -1;
            return 0;
        default:
            return DefWindowProcW(hwnd, message, wparam, lparam);
    }
}

static int nui_register_window_class(void) {
    WNDCLASSEXW window_class;
    HINSTANCE instance;
    instance = GetModuleHandleW(NULL);
    memset(&window_class, 0, sizeof(window_class));
    window_class.cbSize = sizeof(window_class);
    window_class.style = CS_HREDRAW | CS_VREDRAW;
    window_class.lpfnWndProc = naxui_wnd_proc;
    window_class.hInstance = instance;
    window_class.hCursor = LoadCursorW(NULL, (LPCWSTR) IDC_ARROW);
    window_class.hbrBackground = (HBRUSH) GetStockObject(BLACK_BRUSH);
    window_class.lpszClassName = L"NaxUIWin32";
    if (!RegisterClassExW(&window_class) &&
        GetLastError() != ERROR_CLASS_ALREADY_EXISTS) {
        fprintf(stderr, "native: RegisterClassExW failed (%lu)\n",
                (unsigned long) GetLastError());
        return 0;
    }
    return 1;
}

int nu_window_open(int id, int width, int height, const char *title) {
    RECT window_rect;
    wchar_t wide_title[512];
    HINSTANCE instance;
    int title_length;
    const char *backend_env;
    const char *hook_env;
    nu_win32_window_t *window;
    HWND hwnd;

    if (id < 0 || id >= NU_MAX_WINDOWS) {
        fprintf(stderr,
                "native: Windows window id %d is outside the supported [0,%d] range\n",
                id, NU_MAX_WINDOWS - 1);
        return 0;
    }
    if (g_windows[id].used) nu_window_close(id);
    if (width < 1) width = 480;
    if (height < 1) height = 620;

    hook_env = getenv("NAXUI_TEST_HOOKS");
    g_test_hooks = hook_env && strcmp(hook_env, "1") == 0;
    SetProcessDPIAware();
    imm_load();
    acc_load_modules();
    a11y_ensure_root();
    if (!nui_register_window_class()) return 0;

    window = &g_windows[id];
    memset(window, 0, sizeof(*window));
    window->id = id;
    window->width = width;
    window->height = height;
    snprintf(window->title, sizeof(window->title), "%s",
             title ? title : "NaxUI");
    backend_env = getenv("NAXUI_WINDOWS_BACKEND");
    if (backend_env && strcmp(backend_env, "gdi") == 0)
        window->force_backend = 2;
    if (backend_env && strcmp(backend_env, "d3d11") == 0)
        window->force_backend = 1;
    title_length = utf8_to_utf16(title ? title : "NaxUI", wide_title, 512);
    (void) title_length;

    window_rect.left = 0;
    window_rect.top = 0;
    window_rect.right = width;
    window_rect.bottom = height;
    AdjustWindowRectEx(&window_rect, WS_OVERLAPPEDWINDOW, FALSE, 0);

    instance = GetModuleHandleW(NULL);
    g_active_window = id;
    hwnd = CreateWindowExW(
            0, L"NaxUIWin32", wide_title,
            WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN | WS_VISIBLE,
            CW_USEDEFAULT, CW_USEDEFAULT,
            window_rect.right - window_rect.left,
            window_rect.bottom - window_rect.top,
            NULL, NULL, instance, (LPVOID) (intptr_t) id);
    if (!hwnd) {
        fprintf(stderr, "native: CreateWindowExW failed (%lu)\n",
                (unsigned long) GetLastError());
        window->hwnd = NULL;
        window->used = 0;
        return 0;
    }

    g_snapshot = 0;
    window->hwnd = hwnd;
    window->used = 1;
    clip_reset();
    dib_resize(&window->back, width, height);

    if (window->force_backend != 2) {
        if (d3d_init(hwnd, width, height)) {
            window->backend_d3d = 1;
        } else {
            if (window->force_backend == 1) {
                fprintf(stderr,
                        "native: NAXUI_WINDOWS_BACKEND=d3d11 requested but D3D11 initialization failed; no GDI fallback\n");
                window->backend_fail_closed = 1;
                nu_window_close(id);
                return 0;
            }
            fprintf(stderr,
                    "native: D3D11 unavailable; using windows-win32-gdi fallback\n");
        }
    } else {
        fprintf(stderr, "native: NAXUI_WINDOWS_BACKEND=gdi selected; D3D11 not attempted\n");
    }
    wcscpy(g_base_title, wide_title);
    update_backend_marker();

    ShowWindow(hwnd, SW_SHOW);
    UpdateWindow(hwnd);
    SetForegroundWindow(hwnd);
    SetFocus(hwnd);
    g_focus_window = id;
    g_active_window = id;
    return 1;
}

int nu_open(int width, int height, const char *title) {
    return nu_window_open(0, width, height, title);
}

int nu_snapshot_begin(int width, int height) {
    if (width < 1 || height < 1) return 0;
    g_snapshot = 1;
    clip_reset();
    if (!dib_resize(&g_snap, width, height)) {
        g_snapshot = 0;
        return 0;
    }
    memset(g_snap.bits, 0, (size_t) width * (size_t) height * 4U);
    return 1;
}

static uint32_t crc_table[256];
static int crc_ready;

static void crc_init(void) {
    uint32_t value;
    int i;
    if (crc_ready) return;
    for (i = 0; i < 256; i++) {
        value = (uint32_t) i;
        for (int bit = 0; bit < 8; bit++)
            value = (value & 1U) ? (0xedb88320U ^ (value >> 1U)) : (value >> 1U);
        crc_table[i] = value;
    }
    crc_ready = 1;
}

static uint32_t adler32_bytes(const void *data, size_t length) {
    const uint8_t *bytes = (const uint8_t *) data;
    uint32_t a = 1;
    uint32_t b = 0;
    size_t i;
    for (i = 0; i < length; i++) {
        a = (a + bytes[i]) % 65521U;
        b = (b + a) % 65521U;
    }
    return (b << 16U) | a;
}

static void write_be32(FILE *file, uint32_t value) {
    fputc((int) ((value >> 24U) & 0xffU), file);
    fputc((int) ((value >> 16U) & 0xffU), file);
    fputc((int) ((value >> 8U) & 0xffU), file);
    fputc((int) (value & 0xffU), file);
}

static int png_chunk(FILE *file, const char *type, const uint8_t *data,
                     size_t length) {
    uint32_t crc;
    size_t t;
    size_t i;
    crc_init();
    crc = 0xffffffffU;
    for (t = 0; t < 4; t++)
        crc = crc_table[(crc ^ (uint8_t) type[t]) & 0xffU] ^ (crc >> 8U);
    for (i = 0; i < length; i++)
        crc = crc_table[(crc ^ data[i]) & 0xffU] ^ (crc >> 8U);
    crc ^= 0xffffffffU;
    write_be32(file, (uint32_t) length);
    fwrite(type, 1, 4, file);
    if (length) fwrite(data, 1, length, file);
    write_be32(file, crc);
    return ferror(file) ? 0 : 1;
}

static int write_png(const char *path, nu_dib_t *dib) {
    FILE *file;
    uint8_t *raw;
    uint8_t *zlib;
    size_t raw_length;
    size_t zlib_length;
    size_t offset;
    int x;
    int y;
    uint8_t header[13];
    uint32_t adler;
    static const uint8_t signature[8] = {0x89, 'P', 'N', 'G', 0x0d, 0x0a, 0x1a, 0x0a};

    if (!path || !dib || !dib->bits || dib->width < 1 || dib->height < 1)
        return 0;
    raw_length = (size_t) dib->width * 4U * (size_t) dib->height +
                 (size_t) dib->height;
    raw = (uint8_t *) malloc(raw_length);
    if (!raw) return 0;

    for (y = 0; y < dib->height; y++) {
        uint8_t *dst = raw + (size_t) y * ((size_t) dib->width * 4U + 1U);
        uint8_t *src = (uint8_t *) dib->bits +
                       (size_t) y * (size_t) dib->width * 4U;
        *dst++ = 0; // filter: none
        for (x = 0; x < dib->width; x++) {
            dst[0] = src[2];
            dst[1] = src[1];
            dst[2] = src[0];
            dst[3] = 255;
            dst += 4;
            src += 4;
        }
    }

    zlib_length = raw_length + (raw_length / 65535U + 1U) * 5U + 8U;
    zlib = (uint8_t *) malloc(zlib_length);
    if (!zlib) {
        free(raw);
        return 0;
    }
    offset = 0;
    zlib[offset++] = 0x78;
    zlib[offset++] = 0x01;
    for (size_t at = 0; at < raw_length; at += 65535U) {
        size_t count = raw_length - at;
        int final;
        if (count > 65535U) count = 65535U;
        final = (at + count >= raw_length) ? 1 : 0;
        zlib[offset++] = (uint8_t) final;
        zlib[offset++] = (uint8_t) (count & 0xffU);
        zlib[offset++] = (uint8_t) ((count >> 8U) & 0xffU);
        zlib[offset++] = (uint8_t) ((~count) & 0xffU);
        zlib[offset++] = (uint8_t) (((~count) >> 8U) & 0xffU);
        memcpy(zlib + offset, raw + at, count);
        offset += count;
    }
    adler = adler32_bytes(raw, raw_length);
    zlib[offset++] = (uint8_t) ((adler >> 24U) & 0xffU);
    zlib[offset++] = (uint8_t) ((adler >> 16U) & 0xffU);
    zlib[offset++] = (uint8_t) ((adler >> 8U) & 0xffU);
    zlib[offset++] = (uint8_t) (adler & 0xffU);

    header[0] = (uint8_t) ((dib->width >> 24) & 0xff);
    header[1] = (uint8_t) ((dib->width >> 16) & 0xff);
    header[2] = (uint8_t) ((dib->width >> 8) & 0xff);
    header[3] = (uint8_t) (dib->width & 0xff);
    header[4] = (uint8_t) ((dib->height >> 24) & 0xff);
    header[5] = (uint8_t) ((dib->height >> 16) & 0xff);
    header[6] = (uint8_t) ((dib->height >> 8) & 0xff);
    header[7] = (uint8_t) (dib->height & 0xff);
    header[8] = 8;
    header[9] = 6;
    header[10] = 0;
    header[11] = 0;
    header[12] = 0;

    file = fopen(path, "wb");
    if (!file) {
        free(zlib);
        free(raw);
        return 0;
    }
    fwrite(signature, 1, sizeof(signature), file);
    png_chunk(file, "IHDR", header, sizeof(header));
    png_chunk(file, "IDAT", zlib, offset);
    png_chunk(file, "IEND", NULL, 0);
    int ok = ferror(file) == 0;
    fclose(file);
    free(zlib);
    free(raw);
    return ok;
}

int nu_snapshot_end(const char *path) {
    int status;
    if (!g_snapshot || !g_snap.bits) return 1;
    if (nu_diag_enabled()) {
        int min_x;
        int min_y;
        int max_x;
        int max_y;
        int nonpaper = diag_nonpaper_pixels(
            &g_snap, &min_x, &min_y, &max_x, &max_y);
        fprintf(stderr,
                "[gdi] snapshot_end nonpaper=%d bbox=%d,%d..%d,%d "
                "writes=%ld samples center=%06x root=%06x target=%06x\n",
                nonpaper, min_x, min_y, max_x, max_y, g_diag_blend_writes,
                nu_diag_snapshot_pixel(g_snap.width / 2,
                                       g_snap.height / 2),
                nu_diag_snapshot_pixel(34, 474),
                nu_diag_snapshot_pixel(184, 94));
    }
    status = write_png(path, &g_snap) ? 0 : 1;
    dib_free(&g_snap);
    g_snapshot = 0;
    clip_reset();
    return status;
}

void nu_clear(int width, int height, int rgb) {
    nu_dib_t *dib = active_dib();
    int r;
    int g;
    int b;
    clip_reset();
    if (!dib || !dib->bits) return;
    if (g_snapshot) {
        if (!dib_resize(&g_snap, width, height)) return;
        dib = &g_snap;
    } else {
        if (width > 0 && height > 0 &&
            (width != dib->width || height != dib->height)) {
            if (!dib_resize(&g_back, width, height)) return;
            dib = &g_back;
        }
    }
    unpack_rgb(rgb, &r, &g, &b);
    for (int y = 0; y < dib->height; y++) {
        uint8_t *row = (uint8_t *) dib->bits +
                       (size_t) y * (size_t) dib->width * 4U;
        for (int x = 0; x < dib->width; x++) {
            row[x * 4 + 0] = (uint8_t) b;
            row[x * 4 + 1] = (uint8_t) g;
            row[x * 4 + 2] = (uint8_t) r;
            row[x * 4 + 3] = 255;
        }
    }
    g_diag_blend_writes = 0;
    if (g_snapshot && nu_diag_enabled()) {
        fprintf(stderr, "[gdi] clear %dx%d rgb=%06x\n", width, height, rgb);
    }
}

void nu_rect(int x, int y, int width, int height, int rgb, int alpha,
             int radius) {
    int r;
    int g;
    int b;
    naxui_affine_t transform;
    nu_dib_t *dib = active_dib();
    if (!dib || !dib->bits || width <= 0 || height <= 0) return;
    unpack_rgb(rgb, &r, &g, &b);
    if (alpha <= 0) return;
    if (g_snapshot && nu_diag_enabled()) {
        static int rect_logs;
        if (rect_logs < 40) {
            RECT clip = current_clip();
            fprintf(stderr,
                    "[gdi] rect x=%d y=%d w=%d h=%d rgb=%06x alpha=%d "
                    "radius=%d transform=%d clip=%d,%d..%d,%d writes=%ld "
                    "depth=%d overflow=%d ctm=%d\n",
                    x, y, width, height, rgb, alpha, radius,
                    !naxui_affine_is_identity(current_transform()),
                    (int) clip.left, (int) clip.top,
                    (int) clip.right, (int) clip.bottom,
                    g_diag_blend_writes, g_clip_depth, g_clip_overflow,
                    g_ctm_depth);
            if (rect_logs < 4) {
                naxui_affine_t m = current_transform();
                fprintf(stderr,
                        "[gdi]   transform coeff=%lld,%lld,%lld,%lld,%lld,%lld\n",
                        (long long) m.a, (long long) m.b, (long long) m.c,
                        (long long) m.d, (long long) m.tx, (long long) m.ty);
                diag_clip_stack("rect-entry", x, y, width, height);
            }
            rect_logs++;
        }
    }
    transform = current_transform();
    if (!naxui_affine_is_identity(transform)) {
        RECT bounds = transformed_local_aabb(
            x, y, width, height, transform);
        bounds = intersect_rect(bounds, current_clip());
        bounds = intersect_rect(bounds, full_clip(dib));
        for (int row = bounds.top; row < bounds.bottom; row++) {
            for (int col = bounds.left; col < bounds.right; col++) {
                double local_x;
                double local_y;
                if (!naxui_affine_invert_point(transform,
                                               (double) col + 0.5,
                                               (double) row + 0.5,
                                               &local_x, &local_y)) {
                    continue;
                }
                if (inside_round_rect(local_x, local_y, x, y, width, height,
                                      radius)) {
                    blend_pixel(col, row, r, g, b, alpha);
                }
            }
        }
        return;
    }
    if (radius <= 0) {
        for (int row = y; row < y + height; row++) {
            for (int col = x; col < x + width; col++)
                blend_pixel(col, row, r, g, b, alpha);
        }
        return;
    }
    for (int row = y; row < y + height; row++) {
        for (int col = x; col < x + width; col++) {
            if (inside_round_rect(col + 0.5, row + 0.5, x, y, width, height,
                                  radius)) {
                blend_pixel(col, row, r, g, b, alpha);
            }
        }
    }
}

void nu_stroke(int x, int y, int width, int height, int rgb, int alpha,
               int radius, int line_width) {
    int r;
    int g;
    int b;
    int inner_x;
    int inner_y;
    int inner_w;
    int inner_h;
    int inner_radius;
    naxui_affine_t transform;
    nu_dib_t *dib = active_dib();
    if (!dib || !dib->bits || width <= 0 || height <= 0) return;
    if (line_width < 1) line_width = 1;
    unpack_rgb(rgb, &r, &g, &b);
    if (alpha <= 0) return;
    inner_x = x + line_width;
    inner_y = y + line_width;
    inner_w = width - line_width * 2;
    inner_h = height - line_width * 2;
    inner_radius = radius - line_width;
    if (inner_radius < 0) inner_radius = 0;
    transform = current_transform();
    if (!naxui_affine_is_identity(transform)) {
        RECT bounds = transformed_local_aabb(
            x, y, width, height, transform);
        bounds = intersect_rect(bounds, current_clip());
        bounds = intersect_rect(bounds, full_clip(dib));
        for (int row = bounds.top; row < bounds.bottom; row++) {
            for (int col = bounds.left; col < bounds.right; col++) {
                double px;
                double py;
                if (!naxui_affine_invert_point(transform,
                                               (double) col + 0.5,
                                               (double) row + 0.5,
                                               &px, &py)) {
                    continue;
                }
                if (!inside_round_rect(px, py, x, y, width, height, radius))
                    continue;
                if (inner_w > 0 && inner_h > 0 &&
                    inside_round_rect(px, py, inner_x, inner_y, inner_w,
                                      inner_h, inner_radius)) {
                    continue;
                }
                blend_pixel(col, row, r, g, b, alpha);
            }
        }
        return;
    }
    for (int row = y; row < y + height; row++) {
        for (int col = x; col < x + width; col++) {
            double px = col + 0.5;
            double py = row + 0.5;
            if (!inside_round_rect(px, py, x, y, width, height, radius))
                continue;
            if (inner_w > 0 && inner_h > 0 &&
                inside_round_rect(px, py, inner_x, inner_y, inner_w, inner_h,
                                  inner_radius)) {
                continue;
            }
            blend_pixel(col, row, r, g, b, alpha);
        }
    }
}

static double distance_to_segment(double px, double py, double x1, double y1,
                                  double x2, double y2) {
    double dx = x2 - x1;
    double dy = y2 - y1;
    double length_squared = dx * dx + dy * dy;
    double t;
    double cx;
    double cy;
    if (length_squared <= 0.0) {
        dx = px - x1;
        dy = py - y1;
        return sqrt(dx * dx + dy * dy);
    }
    t = ((px - x1) * dx + (py - y1) * dy) / length_squared;
    if (t < 0.0) t = 0.0;
    if (t > 1.0) t = 1.0;
    cx = x1 + dx * t;
    cy = y1 + dy * t;
    dx = px - cx;
    dy = py - cy;
    return sqrt(dx * dx + dy * dy);
}

void nu_line(int x1, int y1, int x2, int y2, int rgb, int alpha,
             int line_width) {
    int r;
    int g;
    int b;
    double radius;
    int min_x;
    int min_y;
    int max_x;
    int max_y;
    naxui_affine_t transform;
    nu_dib_t *dib = active_dib();
    if (!dib || !dib->bits) return;
    if (line_width < 1) line_width = 1;
    unpack_rgb(rgb, &r, &g, &b);
    if (alpha <= 0) return;
    radius = line_width * 0.5;
    min_x = (int) floor((x1 < x2 ? x1 : x2) - radius);
    min_y = (int) floor((y1 < y2 ? y1 : y2) - radius);
    max_x = (int) ceil((x1 > x2 ? x1 : x2) + radius);
    max_y = (int) ceil((y1 > y2 ? y1 : y2) + radius);
    transform = current_transform();
    if (!naxui_affine_is_identity(transform)) {
        RECT bounds = transformed_local_aabb(
            (double) min_x, (double) min_y, (double) (max_x - min_x),
            (double) (max_y - min_y), transform);
        bounds = intersect_rect(bounds, current_clip());
        bounds = intersect_rect(bounds, full_clip(dib));
        for (int row = bounds.top; row < bounds.bottom; row++) {
            for (int col = bounds.left; col < bounds.right; col++) {
                double px;
                double py;
                if (!naxui_affine_invert_point(transform,
                                               (double) col + 0.5,
                                               (double) row + 0.5,
                                               &px, &py)) {
                    continue;
                }
                if (distance_to_segment(px, py, x1, y1, x2, y2) <= radius) {
                    blend_pixel(col, row, r, g, b, alpha);
                }
            }
        }
        return;
    }
    for (int row = min_y; row <= max_y; row++) {
        for (int col = min_x; col <= max_x; col++) {
            if (distance_to_segment(col + 0.5, row + 0.5, x1, y1, x2, y2) <=
                radius) {
                blend_pixel(col, row, r, g, b, alpha);
            }
        }
    }
}

static int nui_draw_text_transformed(int x, int y, const char *text, int size,
                                     int bold, int italic, int rgb, int alpha);

static int nui_draw_text(int x, int y, const char *text, int size, int bold,
                         int italic, int rgb, int alpha) {
    wchar_t wide[8192];
    int length;
    HDC dc;
    HFONT font;
    RECT clip;
    int saved;
    int r;
    int g;
    int b;
    nu_dib_t *dib = active_dib();
    if (!dib || !dib->dc || !text || !*text) return 0;
    if (alpha <= 0) return 1;
    if (!naxui_affine_is_identity(current_transform()) ||
        !clips_are_identity()) {
        return nui_draw_text_transformed(x, y, text, size, bold, italic,
                                         rgb, alpha);
    }
    // An ID2D1DCRenderTarget owns the whole surface it is bound to. Binding
    // the live DIB here lets EndDraw replace pixels that were already painted
    // by nu_rect/nu_stroke before this text run. Wine usually refuses to
    // create the D2D render target, so the GDI fallback below hid this on
    // Linux; real Windows takes the D2D path and could blank the frame. Draw
    // through the private scratch mask and composite it instead.
    if (nu_dw_init()) {
        if (nui_draw_text_transformed(x, y, text, size, bold, italic,
                                      rgb, alpha)) {
            return 1;
        }
    }
    clip = current_clip();
    length = utf8_to_utf16(text, wide, 8192);
    if (length <= 0) return 0;
    font = font_for(size, bold, italic, utf8_has_wide(text));
    if (!font) return 0;
    dc = dib->dc;
    saved = SaveDC(dc);
    IntersectClipRect(dc, clip.left, clip.top, clip.right, clip.bottom);
    SelectObject(dc, font);
    SetBkMode(dc, TRANSPARENT);
    r = (rgb >> 16) & 0xff;
    g = (rgb >> 8) & 0xff;
    b = rgb & 0xff;
    SetTextColor(dc, RGB(r, g, b));
    TextOutW(dc, x, y, wide, length);
    RestoreDC(dc, saved);
    return 1;
}

void nu_text(int x, int y, const char *text, int size, int bold, int rgb,
             int alpha) {
    (void) nui_draw_text(x, y, text, size, bold, 0, rgb, alpha);
}

int nu_text_styled(int x, int y, const char *text, int size, int bold,
                   int italic, int rgb, int alpha) {
    return nui_draw_text(x, y, text, size, bold, italic, rgb, alpha);
}

void nu_flush_text(void) {
    // GDI records text in the same command order as shapes.
}

int nu_image(int x, int y, int width, int height, const char *path,
             int opacity) {
    nu_dib_t *dib = active_dib();
    naxui_image_t decoded;
    naxui_affine_t transform;
    RECT bounds;
    if (!dib || !dib->bits || width <= 0 || height <= 0 || opacity <= 0) {
        return 0;
    }
    if (!naxui_image_decode(path, &decoded)) return 0;
    transform = current_transform();
    if (!naxui_affine_is_identity(transform)) {
        bounds = transformed_local_aabb(x, y, width, height, transform);
        bounds = intersect_rect(bounds, current_clip());
        bounds = intersect_rect(bounds, full_clip(dib));
        for (int row = bounds.top; row < bounds.bottom; row++) {
            for (int col = bounds.left; col < bounds.right; col++) {
                double local_x;
                double local_y;
                int sx;
                int sy;
                const unsigned char *pixel;
                int alpha;
                if (!naxui_affine_invert_point(transform,
                                               (double) col + 0.5,
                                               (double) row + 0.5,
                                               &local_x, &local_y)) {
                    continue;
                }
                if (local_x < x || local_y < y ||
                    local_x >= x + width || local_y >= y + height) {
                    continue;
                }
                sx = (int) floor(((local_x - x) * decoded.width) / width);
                sy = (int) floor(((local_y - y) * decoded.height) / height);
                if (sx < 0) sx = 0;
                if (sx >= decoded.width) sx = decoded.width - 1;
                if (sy < 0) sy = 0;
                if (sy >= decoded.height) sy = decoded.height - 1;
                pixel = decoded.rgba +
                        ((size_t) sy * (size_t) decoded.width +
                         (size_t) sx) * 4U;
                alpha = (int) pixel[3] * opacity / 255;
                blend_pixel(col, row, pixel[0], pixel[1], pixel[2], alpha);
            }
        }
        return 1;
    }
    for (int row = 0; row < height; ++row) {
        int sy = row * decoded.height / height;
        if (sy < 0) sy = 0;
        if (sy >= decoded.height) sy = decoded.height - 1;
        for (int col = 0; col < width; ++col) {
            int sx = col * decoded.width / width;
            if (sx < 0) sx = 0;
            if (sx >= decoded.width) sx = decoded.width - 1;
            const unsigned char *pixel =
                decoded.rgba + ((size_t) sy * (size_t) decoded.width +
                                (size_t) sx) * 4U;
            int alpha = (int) pixel[3] * opacity / 255;
            blend_pixel(x + col, y + row, pixel[0], pixel[1], pixel[2], alpha);
        }
    }
    return 1;
}

int nu_svg(int x, int y, int width, int height, const char *commands,
           int opacity) {
    (void) x;
    (void) y;
    (void) width;
    (void) height;
    (void) commands;
    (void) opacity;
    // The Windows GDI backend intentionally fails closed for SVG in this
    // release. Core renders an explicit placeholder rather than a fake box.
    return 0;
}

int nu_measure_text(const char *text, int size, int bold) {
    wchar_t wide[8192];
    int length;
    HDC dc;
    HFONT font;
    SIZE extent;
    int saved;
    int dw_width;
    if (!text || !*text || size <= 0) return 0;
    if (nu_dw_text_metrics(text, size, bold, 0, utf8_has_wide(text),
                           &dw_width, NULL, NULL)) {
        return dw_width;
    }
    length = utf8_to_utf16(text, wide, 8192);
    if (length <= 0) return 0;
    dc = metrics_dc();
    if (!dc) return 0;
    font = font_for(size, bold, 0, utf8_has_wide(text));
    if (!font) return 0;
    saved = SaveDC(dc);
    SelectObject(dc, font);
    if (!GetTextExtentPoint32W(dc, wide, length, &extent)) extent.cx = 0;
    RestoreDC(dc, saved);
    return extent.cx;
}

int nu_measure_text_metric(const char *text, int size, int bold, int selector) {
    wchar_t wide[8192];
    int length;
    HDC dc;
    HFONT font;
    TEXTMETRICW metrics;
    int saved;
    int dw_ascent;
    int dw_descent;
    if (selector == 0) return nu_measure_text(text, size, bold);
    if (selector == 3 || selector == 4) {
        const char *probe = (text && text[0]) ? text : "H";
        int wide_flag = utf8_has_wide(probe);
        int cap = 0;
        if (size <= 0) return -1;
        // DirectWrite is the primary text path, so its font metrics are the
        // only real cap source here. Without it the caller keeps the line box
        // rather than guessing a cap ratio.
        if (!nu_dw_text_metrics(probe, size, bold, 0, wide_flag, NULL,
                                &dw_ascent, &dw_descent) ||
            !nu_dw_cap_height(size, bold, 0, wide_flag, &cap) || cap <= 0) {
            return -1;
        }
        if (selector == 3) return cap;
        if (dw_ascent < cap) return -1;
        return dw_ascent - cap;
    }
    if (selector != 1 && selector != 2) return -1;
    if (!text || !*text || size <= 0) return -1;
    if (nu_dw_text_metrics(text, size, bold, 0, utf8_has_wide(text), NULL,
                           &dw_ascent, &dw_descent)) {
        return selector == 1 ? dw_ascent : dw_descent;
    }
    length = utf8_to_utf16(text, wide, 8192);
    if (length <= 0) return -1;
    dc = metrics_dc();
    if (!dc) return -1;
    font = font_for(size, bold, 0, utf8_has_wide(text));
    if (!font) return -1;
    saved = SaveDC(dc);
    SelectObject(dc, font);
    if (!GetTextMetricsW(dc, &metrics)) {
        RestoreDC(dc, saved);
        return -1;
    }
    RestoreDC(dc, saved);
    if (selector == 1) return (int) metrics.tmAscent;
    return (int) metrics.tmDescent;
}

int nu_measure_text_styled(const char *text, int size, int bold, int italic,
                           int selector) {
    wchar_t wide[8192];
    int length;
    HDC dc;
    HFONT font;
    SIZE extent;
    TEXTMETRICW metrics;
    int saved;
    int dw_width;
    int dw_ascent;
    int dw_descent;
    if (selector < 0 || selector > 2) return -1;
    if (!text || !*text || size <= 0) return selector == 0 ? 0 : -1;
    if (nu_dw_text_metrics(text, size, bold, italic, utf8_has_wide(text),
                           &dw_width, &dw_ascent, &dw_descent)) {
        if (selector == 0) return dw_width;
        return selector == 1 ? dw_ascent : dw_descent;
    }
    length = utf8_to_utf16(text, wide, 8192);
    if (length <= 0) return selector == 0 ? 0 : -1;
    dc = metrics_dc();
    if (!dc) return selector == 0 ? 0 : -1;
    font = font_for(size, bold, italic, utf8_has_wide(text));
    if (!font) return selector == 0 ? 0 : -1;
    saved = SaveDC(dc);
    SelectObject(dc, font);
    if (selector == 0) {
        if (!GetTextExtentPoint32W(dc, wide, length, &extent)) extent.cx = 0;
        RestoreDC(dc, saved);
        return extent.cx;
    }
    if (!GetTextMetricsW(dc, &metrics)) {
        RestoreDC(dc, saved);
        return -1;
    }
    RestoreDC(dc, saved);
    if (selector == 1) return (int) metrics.tmAscent;
    return (int) metrics.tmDescent;
}

static int mask_has_alpha(const nu_dib_t *dib, int width, int height) {
    if (!dib || !dib->bits) return 0;
    for (int y = 0; y < height; y++) {
        const uint8_t *row = (const uint8_t *) dib->bits +
                             (size_t) y * (size_t) dib->width * 4U;
        for (int x = 0; x < width; x++) {
            if (row[x * 4 + 3] != 0) return 1;
        }
    }
    return 0;
}

static void mask_sample(const nu_dib_t *dib, int sample_w, int sample_h,
                        double u, double v, int rgb, int premultiplied,
                        int *out_r, int *out_g, int *out_b, int *out_a) {
    double sx;
    double sy;
    double fx;
    double fy;
    double sum_r = 0.0;
    double sum_g = 0.0;
    double sum_b = 0.0;
    double sum_a = 0.0;
    double sum_c = 0.0;
    int x0;
    int y0;
    sx = u - 0.5;
    sy = v - 0.5;
    x0 = (int) floor(sx);
    y0 = (int) floor(sy);
    fx = sx - (double) x0;
    fy = sy - (double) y0;
    for (int dy = 0; dy < 2; dy++) {
        for (int dx = 0; dx < 2; dx++) {
            int px;
            int py;
            double weight;
            const uint8_t *pixel;
            weight = (dx ? fx : 1.0 - fx) * (dy ? fy : 1.0 - fy);
            px = x0 + dx;
            py = y0 + dy;
            if (px < 0) px = 0;
            if (px >= sample_w) px = sample_w - 1;
            if (py < 0) py = 0;
            if (py >= sample_h) py = sample_h - 1;
            pixel = (const uint8_t *) dib->bits +
                    (size_t) py * (size_t) dib->width * 4U +
                    (size_t) px * 4U;
            if (premultiplied) {
                sum_r += (double) pixel[2] * weight;
                sum_g += (double) pixel[1] * weight;
                sum_b += (double) pixel[0] * weight;
                sum_a += (double) pixel[3] * weight;
            } else {
                int luma = ((int) pixel[2] * 299 + (int) pixel[1] * 587 +
                            (int) pixel[0] * 114) / 1000;
                int coverage = 255 - luma;
                if (coverage < 0) coverage = 0;
                if (coverage > 255) coverage = 255;
                sum_c += (double) coverage * weight;
            }
        }
    }
    if (premultiplied) {
        int alpha = (int) (sum_a + 0.5);
        if (alpha <= 0) {
            *out_r = 0;
            *out_g = 0;
            *out_b = 0;
            *out_a = 0;
            return;
        }
        if (alpha > 255) alpha = 255;
        *out_r = (int) (sum_r * 255.0 / (double) alpha + 0.5);
        *out_g = (int) (sum_g * 255.0 / (double) alpha + 0.5);
        *out_b = (int) (sum_b * 255.0 / (double) alpha + 0.5);
        if (*out_r > 255) *out_r = 255;
        if (*out_g > 255) *out_g = 255;
        if (*out_b > 255) *out_b = 255;
        if (*out_r < 0) *out_r = 0;
        if (*out_g < 0) *out_g = 0;
        if (*out_b < 0) *out_b = 0;
        *out_a = alpha;
        return;
    }
    *out_r = (rgb >> 16) & 0xff;
    *out_g = (rgb >> 8) & 0xff;
    *out_b = rgb & 0xff;
    *out_a = (int) (sum_c + 0.5);
    if (*out_a > 255) *out_a = 255;
    if (*out_a < 0) *out_a = 0;
}

static int draw_gdi_text_mask(const char *text, int size, int bold,
                              int italic, int wide) {
    wchar_t wide_text[8192];
    int length;
    HDC dc;
    HFONT font;
    int saved;
    if (!g_text_scratch.dc) return 0;
    length = utf8_to_utf16(text, wide_text, 8192);
    if (length <= 0) return 0;
    font = font_for(size, bold, italic, wide);
    if (!font) return 0;
    dc = g_text_scratch.dc;
    saved = SaveDC(dc);
    SelectObject(dc, font);
    SetBkMode(dc, TRANSPARENT);
    SetTextColor(dc, RGB(0, 0, 0));
    TextOutW(dc, NU_TEXT_MASK_PAD, NU_TEXT_MASK_PAD, wide_text, length);
    RestoreDC(dc, saved);
    return 1;
}

static int nui_draw_text_transformed(int x, int y, const char *text, int size,
                                     int bold, int italic, int rgb, int alpha) {
    nu_dib_t *dib = active_dib();
    naxui_affine_t transform;
    RECT bounds;
    int wide;
    int text_w;
    int ascent = -1;
    int descent = -1;
    int mask_w;
    int mask_h;
    int premultiplied;
    if (!dib || !dib->bits || !text || !*text || size <= 0) return 0;
    wide = utf8_has_wide(text);
    text_w = nu_measure_text_styled(text, size, bold, italic, 0);
    if (text_w <= 0) return 0;
    if (!nu_dw_text_metrics(text, size, bold, italic, wide, NULL,
                            &ascent, &descent)) {
        HDC dc = metrics_dc();
        HFONT font = dc ? font_for(size, bold, italic, wide) : NULL;
        if (dc && font) {
            TEXTMETRICW metrics;
            int saved = SaveDC(dc);
            SelectObject(dc, font);
            if (GetTextMetricsW(dc, &metrics)) {
                ascent = (int) metrics.tmAscent;
                descent = (int) metrics.tmDescent;
            }
            RestoreDC(dc, saved);
        }
    }
    if (ascent < 0) ascent = size;
    if (descent < 0) descent = size / 3;
    mask_w = text_w + NU_TEXT_MASK_PAD * 2;
    mask_h = ascent + descent + NU_TEXT_MASK_PAD * 2;
    if (mask_w < 1) mask_w = 1;
    if (mask_h < 1) mask_h = 1;
    if (mask_w > 16384 || mask_h > 1024) {
        fprintf(stderr,
                "native: transformed text mask exceeds %dx%d (requested %dx%d)\n",
                16384, 1024, mask_w, mask_h);
        return 0;
    }
    if (!dib_ensure_at_least(&g_text_scratch, mask_w, mask_h)) return 0;
    for (int row = 0; row < mask_h; row++) {
        memset((uint8_t *) g_text_scratch.bits +
                   (size_t) row * (size_t) g_text_scratch.width * 4U,
               0, (size_t) mask_w * 4U);
    }
    premultiplied = nu_dw_draw_text(
        g_text_scratch.dc, g_text_scratch.width, g_text_scratch.height,
        NU_TEXT_MASK_PAD, NU_TEXT_MASK_PAD, text, size, bold, italic, wide,
        rgb, 255, 0, 0, mask_w, mask_h);
    if (premultiplied && !mask_has_alpha(&g_text_scratch, mask_w, mask_h)) {
        premultiplied = 0;
    }
    if (!premultiplied) {
        for (int row = 0; row < mask_h; row++) {
            memset((uint8_t *) g_text_scratch.bits +
                       (size_t) row * (size_t) g_text_scratch.width * 4U,
                   255, (size_t) mask_w * 4U);
        }
        if (!draw_gdi_text_mask(text, size, bold, italic, wide)) return 0;
    }
    transform = current_transform();
    bounds = transformed_local_aabb(
        (double) x - NU_TEXT_MASK_PAD, (double) y - NU_TEXT_MASK_PAD,
        (double) mask_w, (double) mask_h, transform);
    bounds = intersect_rect(bounds, current_clip());
    bounds = intersect_rect(bounds, full_clip(dib));
    for (int row = bounds.top; row < bounds.bottom; row++) {
        for (int col = bounds.left; col < bounds.right; col++) {
            double local_x;
            double local_y;
            double u;
            double v;
            int r = 0;
            int g = 0;
            int b = 0;
            int a = 0;
            if (!naxui_affine_invert_point(transform, (double) col + 0.5,
                                           (double) row + 0.5, &local_x,
                                           &local_y)) {
                continue;
            }
            u = local_x - ((double) x - NU_TEXT_MASK_PAD);
            v = local_y - ((double) y - NU_TEXT_MASK_PAD);
            if (u < 0.0 || v < 0.0 || u >= (double) mask_w ||
                v >= (double) mask_h) {
                continue;
            }
            mask_sample(&g_text_scratch, mask_w, mask_h, u, v, rgb,
                        premultiplied,
                        &r, &g, &b, &a);
            a = a * alpha / 255;
            if (a > 0) blend_pixel(col, row, r, g, b, a);
        }
    }
    return 1;
}

void nu_push_clip(int x, int y, int width, int height) {
    if (g_clip_depth >= NU_CLIP_MAX) {
        g_clip_overflow++;
        if (g_snapshot && nu_diag_enabled()) {
            fprintf(stderr,
                    "[gdi] push_clip OVERFLOW rect=%d,%d %dx%d depth=%d\n",
                    x, y, width, height, g_clip_depth);
        }
        return;
    }
    g_clip[g_clip_depth].transform = current_transform();
    g_clip[g_clip_depth].x = x;
    g_clip[g_clip_depth].y = y;
    g_clip[g_clip_depth].w = width;
    g_clip[g_clip_depth].h = height;
    g_clip_depth++;
    diag_clip_stack("push_clip", x, y, width, height);
}

void nu_pop_clip(void) {
    if (g_clip_overflow > 0) {
        g_clip_overflow--;
    } else if (g_clip_depth > 0) {
        g_clip_depth--;
    }
    diag_clip_stack("pop_clip", 0, 0, 0, 0);
}

void nu_push_transform(int center_x, int center_y, int translate_x, int translate_y,
                       int scale_milli, int rotate_milli) {
    naxui_affine_t local;
    if (g_ctm_depth >= NU_CTM_MAX) {
        g_ctm_overflow++;
        return;
    }
    local = naxui_affine_from_transform(
        center_x, center_y, translate_x, translate_y, scale_milli,
        rotate_milli);
    if (g_snapshot && nu_diag_enabled()) {
        fprintf(stderr,
                "[gdi] push_transform center=%d,%d translate=%d,%d "
                "scale_milli=%d rotate_milli=%d cosine=%lld local.a=%lld "
                "local.tx=%lld ctm=%d\n",
                center_x, center_y, translate_x, translate_y, scale_milli,
                rotate_milli, (long long) naxui_cos_scaled_mdeg(rotate_milli),
                (long long) local.a, (long long) local.tx, g_ctm_depth);
    }
    g_ctm[g_ctm_depth] = naxui_affine_compose(current_transform(), local);
    g_ctm_depth++;
}

void nu_pop_transform(void) {
    if (g_ctm_overflow > 0) {
        g_ctm_overflow--;
    } else if (g_ctm_depth > 0) {
        g_ctm_depth--;
    }
}

void nu_push_affine(int a, int b, int c, int d, int tx, int ty) {
    naxui_affine_t local;
    if (g_ctm_depth >= NU_CTM_MAX) {
        g_ctm_overflow++;
        return;
    }
    local = naxui_affine_from_fixed(a, b, c, d, tx, ty);
    g_ctm[g_ctm_depth] = naxui_affine_compose(current_transform(), local);
    g_ctm_depth++;
}

void nu_pop_affine(void) {
    nu_pop_transform();
}

int nu_transform_supported(void) {
    return 1;
}

void nu_present(void) {
    RECT client;
    HDC dc;
    if (g_snapshot || !g_hwnd) return;
    if (!GetClientRect(g_hwnd, &client)) return;
    if (g_backend_d3d && g_d3d.ready) {
        if (d3d_present(rect_width(&client), rect_height(&client))) return;
        fprintf(stderr,
                "native: D3D11 presentation failed; dropping the GPU backend\n");
        d3d_release();
        g_backend_d3d = 0;
        update_backend_marker();
        if (g_force_backend == 1) {
            fprintf(stderr,
                    "native: NAXUI_WINDOWS_BACKEND=d3d11 requested; refusing the GDI fallback after presentation failure\n");
            g_backend_fail_closed = 1;
            event_push_close(g_active_window);
            return;
        }
        fprintf(stderr,
                "native: falling back to windows-win32-gdi after D3D11 present failure\n");
    }
    dc = GetDC(g_hwnd);
    if (!dc) return;
    paint_dib_to_dc(dc, rect_width(&client), rect_height(&client));
    ReleaseDC(g_hwnd, dc);
}

int nu_poll(void) {
    MSG message;
    if (g_queue_count == 0) {
        while (g_queue_count == 0 &&
               PeekMessageW(&message, NULL, 0, 0, PM_REMOVE)) {
            if (message.message == WM_QUIT) {
                for (int i = 0; i < NU_MAX_WINDOWS; i++) {
                    if (!g_windows[i].used || !g_windows[i].hwnd) continue;
                    g_active_window = i;
                    event_push_close(i);
                }
                break;
            }
            if (g_desktop_accel &&
                TranslateAcceleratorW(nui_focus_hwnd(), g_desktop_accel,
                                      &message)) {
                continue;
            }
            TranslateMessage(&message);
            DispatchMessageW(&message);
        }
    }
    if (g_queue_count == 0) return 0;
    g_current = g_queue[g_queue_head];
    g_queue_head = (g_queue_head + 1) % NU_EVENT_QUEUE;
    g_queue_count--;
    return g_current.code;
}

int nu_event_window(void) { return g_current.window_id; }

int nu_window_count(void) {
    int count = 0;
    for (int i = 0; i < NU_MAX_WINDOWS; i++) {
        if (g_windows[i].used && g_windows[i].hwnd) count++;
    }
    return count;
}

int nu_window_exists(int id) {
    if (id < 0 || id >= NU_MAX_WINDOWS) return 0;
    return g_windows[id].used && g_windows[id].hwnd ? 1 : 0;
}

int nu_select_window(int id) {
    if (id < 0 || id >= NU_MAX_WINDOWS) return 0;
    if (!g_windows[id].used || !g_windows[id].hwnd) return 0;
    g_active_window = id;
    return 1;
}

int nu_window_focus(int id) {
    if (!nu_window_exists(id)) return 0;
    g_active_window = id;
    g_focus_window = id;
    SetForegroundWindow(g_windows[id].hwnd);
    SetFocus(g_windows[id].hwnd);
    return 1;
}

const char *nu_window_title(int id) {
    if (id < 0 || id >= NU_MAX_WINDOWS || !g_windows[id].used) return "";
    return g_windows[id].title;
}

int nu_window_width(int id) {
    if (id < 0 || id >= NU_MAX_WINDOWS || !g_windows[id].used) return 0;
    return g_windows[id].width;
}

int nu_window_height(int id) {
    if (id < 0 || id >= NU_MAX_WINDOWS || !g_windows[id].used) return 0;
    return g_windows[id].height;
}

static DWORD nui_win32_frame_style(nu_win32_window_t *window) {
    DWORD style = WS_CLIPCHILDREN | WS_VISIBLE;
    if (window && window->borderless) {
        style |= WS_POPUP;
    } else {
        style |= WS_OVERLAPPEDWINDOW;
    }
    return style;
}

static int nui_win32_apply_frame(nu_win32_window_t *window) {
    HWND hwnd;
    DWORD style;
    RECT client;
    RECT outer;
    if (!window || !window->used || !window->hwnd) return 0;
    hwnd = window->hwnd;
    style = nui_win32_frame_style(window);
    if (!GetClientRect(hwnd, &client)) {
        client.left = 0;
        client.top = 0;
        client.right = window->width;
        client.bottom = window->height;
    }
    outer.left = 0;
    outer.top = 0;
    outer.right = client.right - client.left;
    outer.bottom = client.bottom - client.top;
    AdjustWindowRectEx(&outer, style, FALSE, 0);
    SetWindowLongPtrW(hwnd, GWL_STYLE, (LONG_PTR) style);
    return SetWindowPos(hwnd, NULL, 0, 0, outer.right - outer.left,
                        outer.bottom - outer.top,
                        SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE |
                            SWP_FRAMECHANGED)
               ? 1
               : 0;
}

static int nui_win32_leave_fullscreen(nu_win32_window_t *window) {
    HWND hwnd;
    if (!window || !window->used || !window->hwnd) return 0;
    if (!window->fullscreen) return 1;
    hwnd = window->hwnd;
    window->fullscreen = 0;
    SetWindowLongPtrW(hwnd, GWL_STYLE,
                      (LONG_PTR) nui_win32_frame_style(window));
    if (window->fullscreen_restore_valid) {
        SetWindowPlacement(hwnd, &window->fullscreen_restore);
        window->fullscreen_restore_valid = 0;
    }
    SetWindowPos(hwnd, NULL, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE |
                     SWP_FRAMECHANGED | SWP_SHOWWINDOW);
    return 1;
}

static int nui_win32_enter_fullscreen(nu_win32_window_t *window) {
    HWND hwnd;
    HMONITOR monitor;
    MONITORINFO info;
    WINDOWPLACEMENT placement;
    if (!window || !window->used || !window->hwnd) return 0;
    if (window->fullscreen) return 1;
    if (window->borderless) {
        fprintf(stderr,
                "native: Windows cannot enter fullscreen from borderless "
                "window id=%d; enable the standard frame first\n",
                window->id);
        return 0;
    }
    hwnd = window->hwnd;
    memset(&placement, 0, sizeof(placement));
    placement.length = sizeof(placement);
    if (GetWindowPlacement(hwnd, &placement)) {
        window->fullscreen_restore = placement;
        window->fullscreen_restore_valid = 1;
    } else {
        window->fullscreen_restore_valid = 0;
    }
    SetWindowLongPtrW(hwnd, GWL_STYLE,
                      (LONG_PTR) (WS_POPUP | WS_CLIPCHILDREN | WS_VISIBLE));
    window->fullscreen = 1;
    monitor = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
    memset(&info, 0, sizeof(info));
    info.cbSize = sizeof(info);
    if (monitor && GetMonitorInfoW(monitor, &info)) {
        if (!SetWindowPos(hwnd, HWND_TOP, info.rcMonitor.left,
                          info.rcMonitor.top,
                          info.rcMonitor.right - info.rcMonitor.left,
                          info.rcMonitor.bottom - info.rcMonitor.top,
                          SWP_FRAMECHANGED | SWP_SHOWWINDOW |
                              SWP_NOACTIVATE)) {
            nui_win32_leave_fullscreen(window);
            return 0;
        }
    } else {
        ShowWindow(hwnd, SW_MAXIMIZE);
    }
    return 1;
}

int nu_window_set_mode(int id, int mode) {
    nu_win32_window_t *window;
    if (id < 0 || id >= NU_MAX_WINDOWS) return 0;
    window = &g_windows[id];
    if (!window->used || !window->hwnd) return 0;
    if (mode == NU_WINDOW_MODE_RESTORED) {
        nui_win32_leave_fullscreen(window);
        ShowWindow(window->hwnd, SW_RESTORE);
        return 1;
    }
    if (mode == NU_WINDOW_MODE_MAXIMIZED) {
        nui_win32_leave_fullscreen(window);
        if (window->borderless) {
            fprintf(stderr,
                    "native: Windows cannot maximize borderless window id=%d\n",
                    id);
            return 0;
        }
        ShowWindow(window->hwnd, SW_MAXIMIZE);
        return 1;
    }
    if (mode == NU_WINDOW_MODE_MINIMIZED) {
        nui_win32_leave_fullscreen(window);
        ShowWindow(window->hwnd, SW_MINIMIZE);
        return 1;
    }
    if (mode == NU_WINDOW_MODE_FULLSCREEN) {
        return nui_win32_enter_fullscreen(window);
    }
    fprintf(stderr, "native: Windows unknown window mode %d for id=%d\n", mode,
            id);
    return 0;
}

int nu_window_mode(int id) {
    nu_win32_window_t *window;
    if (id < 0 || id >= NU_MAX_WINDOWS) return -1;
    window = &g_windows[id];
    if (!window->used || !window->hwnd) return -1;
    if (window->fullscreen) return NU_WINDOW_MODE_FULLSCREEN;
    if (IsIconic(window->hwnd)) return NU_WINDOW_MODE_MINIMIZED;
    if (IsZoomed(window->hwnd)) return NU_WINDOW_MODE_MAXIMIZED;
    return NU_WINDOW_MODE_RESTORED;
}

int nu_window_set_position(int id, int x, int y) {
    nu_win32_window_t *window;
    if (id < 0 || id >= NU_MAX_WINDOWS) return 0;
    window = &g_windows[id];
    if (!window->used || !window->hwnd) return 0;
    if (window->fullscreen) {
        fprintf(stderr,
                "native: Windows cannot move window id=%d while it is "
                "fullscreen\n",
                id);
        return 0;
    }
    return SetWindowPos(window->hwnd, NULL, x, y, 0, 0,
                        SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE)
               ? 1
               : 0;
}

int nu_window_position_known(int id) {
    if (id < 0 || id >= NU_MAX_WINDOWS) return 0;
    return g_windows[id].used && g_windows[id].hwnd ? 1 : 0;
}

int nu_window_position_x(int id) {
    RECT rect;
    if (id < 0 || id >= NU_MAX_WINDOWS || !g_windows[id].used ||
        !g_windows[id].hwnd) {
        return 0;
    }
    if (!GetWindowRect(g_windows[id].hwnd, &rect)) return 0;
    return rect.left;
}

int nu_window_position_y(int id) {
    RECT rect;
    if (id < 0 || id >= NU_MAX_WINDOWS || !g_windows[id].used ||
        !g_windows[id].hwnd) {
        return 0;
    }
    if (!GetWindowRect(g_windows[id].hwnd, &rect)) return 0;
    return rect.top;
}

int nu_window_set_borderless(int id, int borderless) {
    nu_win32_window_t *window;
    int previous;
    if (id < 0 || id >= NU_MAX_WINDOWS) return 0;
    window = &g_windows[id];
    if (!window->used || !window->hwnd) return 0;
    if (window->fullscreen) {
        fprintf(stderr,
                "native: Windows cannot change borderless state for window "
                "id=%d while it is fullscreen\n",
                id);
        return 0;
    }
    previous = window->borderless;
    borderless = borderless ? 1 : 0;
    if (previous == borderless) return 1;
    if (IsZoomed(window->hwnd) || IsIconic(window->hwnd)) {
        ShowWindow(window->hwnd, SW_RESTORE);
    }
    window->borderless = borderless;
    if (!nui_win32_apply_frame(window)) {
        window->borderless = previous;
        nui_win32_apply_frame(window);
        return 0;
    }
    return 1;
}

int nu_window_borderless(int id) {
    if (id < 0 || id >= NU_MAX_WINDOWS) return -1;
    if (!g_windows[id].used || !g_windows[id].hwnd) return -1;
    return g_windows[id].borderless ? 1 : 0;
}

typedef HRESULT (WINAPI *PFN_GetDpiForMonitor)(HMONITOR, int, UINT *, UINT *);
typedef UINT (WINAPI *PFN_GetDpiForWindow)(HWND);

typedef struct {
    HMONITOR handle;
    RECT rect;
    RECT work;
    int primary;
    UINT dpi;
} nui_monitor_t;

static nui_monitor_t g_monitors[NU_MONITOR_MAX];
static int g_monitor_count;
static PFN_GetDpiForMonitor g_get_dpi_for_monitor;
static PFN_GetDpiForWindow g_get_dpi_for_window;
static int g_dpi_api_loaded;

static void nui_load_dpi_api(void) {
    HMODULE shcore;
    HMODULE user32;
    if (g_dpi_api_loaded) return;
    g_dpi_api_loaded = 1;
    shcore = LoadLibraryW(L"Shcore.dll");
    if (shcore) {
        g_get_dpi_for_monitor = (PFN_GetDpiForMonitor) (void *) GetProcAddress(
            shcore, "GetDpiForMonitor");
    }
    user32 = GetModuleHandleW(L"user32.dll");
    if (user32) {
        g_get_dpi_for_window = (PFN_GetDpiForWindow) (void *) GetProcAddress(
            user32, "GetDpiForWindow");
    }
}

static BOOL CALLBACK nui_monitor_enum_cb(HMONITOR handle, HDC dc,
                                         LPRECT rect, LPARAM data) {
    MONITORINFO info;
    nui_monitor_t *monitor;
    (void) dc;
    (void) rect;
    (void) data;
    if (!handle || g_monitor_count >= NU_MONITOR_MAX) return FALSE;
    memset(&info, 0, sizeof(info));
    info.cbSize = sizeof(info);
    if (!GetMonitorInfoW(handle, &info)) return TRUE;
    monitor = &g_monitors[g_monitor_count];
    memset(monitor, 0, sizeof(*monitor));
    monitor->handle = handle;
    monitor->rect = info.rcMonitor;
    monitor->work = info.rcWork;
    monitor->primary = (info.dwFlags & MONITORINFOF_PRIMARY) ? 1 : 0;
    monitor->dpi = 96;
    if (g_get_dpi_for_monitor) {
        UINT dpi_x = 96;
        UINT dpi_y = 96;
        if (SUCCEEDED(g_get_dpi_for_monitor(handle, 0 /* MDT_EFFECTIVE_DPI */,
                                            &dpi_x, &dpi_y)) &&
            dpi_x > 0) {
            monitor->dpi = dpi_x;
        }
    }
    g_monitor_count++;
    return TRUE;
}

static int nui_refresh_monitors(void) {
    nui_load_dpi_api();
    g_monitor_count = 0;
    EnumDisplayMonitors(NULL, NULL, nui_monitor_enum_cb, 0);
    return g_monitor_count;
}

static int nui_monitor_scale_milli_at(int index) {
    int dpi;
    if (index < 0 || index >= g_monitor_count) return 0;
    dpi = (int) g_monitors[index].dpi;
    if (dpi <= 0) dpi = 96;
    return MulDiv(dpi, 1000, 96);
}

int nu_monitor_count(void) {
    return nui_refresh_monitors();
}

int nu_monitor_primary(void) {
    int index;
    if (nui_refresh_monitors() <= 0) return -1;
    for (index = 0; index < g_monitor_count; index++) {
        if (g_monitors[index].primary) return index;
    }
    return 0;
}

int nu_monitor_x(int index) {
    nui_refresh_monitors();
    if (index < 0 || index >= g_monitor_count) return 0;
    return g_monitors[index].rect.left;
}

int nu_monitor_y(int index) {
    nui_refresh_monitors();
    if (index < 0 || index >= g_monitor_count) return 0;
    return g_monitors[index].rect.top;
}

int nu_monitor_width(int index) {
    nui_refresh_monitors();
    if (index < 0 || index >= g_monitor_count) return 0;
    return g_monitors[index].rect.right - g_monitors[index].rect.left;
}

int nu_monitor_height(int index) {
    nui_refresh_monitors();
    if (index < 0 || index >= g_monitor_count) return 0;
    return g_monitors[index].rect.bottom - g_monitors[index].rect.top;
}

int nu_monitor_work_x(int index) {
    nui_refresh_monitors();
    if (index < 0 || index >= g_monitor_count) return 0;
    return g_monitors[index].work.left;
}

int nu_monitor_work_y(int index) {
    nui_refresh_monitors();
    if (index < 0 || index >= g_monitor_count) return 0;
    return g_monitors[index].work.top;
}

int nu_monitor_work_width(int index) {
    nui_refresh_monitors();
    if (index < 0 || index >= g_monitor_count) return 0;
    return g_monitors[index].work.right - g_monitors[index].work.left;
}

int nu_monitor_work_height(int index) {
    nui_refresh_monitors();
    if (index < 0 || index >= g_monitor_count) return 0;
    return g_monitors[index].work.bottom - g_monitors[index].work.top;
}

int nu_monitor_scale_milli(int index) {
    nui_refresh_monitors();
    return nui_monitor_scale_milli_at(index);
}

int nu_window_monitor(int id) {
    HMONITOR handle;
    int index;
    if (id < 0 || id >= NU_MAX_WINDOWS || !g_windows[id].used ||
        !g_windows[id].hwnd) {
        return -1;
    }
    nui_refresh_monitors();
    handle = MonitorFromWindow(g_windows[id].hwnd, MONITOR_DEFAULTTONEAREST);
    for (index = 0; index < g_monitor_count; index++) {
        if (g_monitors[index].handle == handle) return index;
    }
    return nu_monitor_primary();
}

int nu_window_scale_milli(int id) {
    if (id < 0 || id >= NU_MAX_WINDOWS || !g_windows[id].used ||
        !g_windows[id].hwnd) {
        return 0;
    }
    nui_load_dpi_api();
    if (g_get_dpi_for_window) {
        UINT dpi = g_get_dpi_for_window(g_windows[id].hwnd);
        if (dpi > 0) return MulDiv((int) dpi, 1000, 96);
    }
    return nu_monitor_scale_milli(nu_window_monitor(id));
}

int nu_event_x(void) { return g_current.x; }
int nu_event_y(void) { return g_current.y; }
int nu_event_width(void) { return g_current.width; }
int nu_event_height(void) { return g_current.height; }
int nu_event_key(void) { return g_current.key; }
int nu_event_scroll(void) { return g_current.scroll; }
int nu_event_scroll_x(void) { return g_current.scroll_x; }
int nu_event_shift(void) { return g_current.shift; }
int nu_event_ctrl(void) { return g_current.ctrl; }
int nu_event_alt(void) { return g_current.alt; }
int nu_event_meta(void) { return g_current.meta; }
int nu_event_repeat(void) { return g_current.repeat; }
const char *nu_event_text(void) { return g_current.text; }

void nu_resize(int width, int height) {
    if (width < 1 || height < 1) return;
    g_win_w = width;
    g_win_h = height;
    if (!g_snapshot) {
        dib_resize(&g_back, width, height);
        clip_reset();
    }
}

void nu_set_a11y_json(const char *json) {
    if (!json) return;
    snprintf(g_a11y_json, sizeof(g_a11y_json), "%s", json);
    a11y_ensure_root();
    a11y_parse_tree();
    uia_notify_structure_changed();
    if (getenv("NAXUI_TRACE_IME")) {
        const char *value = strstr(g_a11y_json, "\"value\"");
        fprintf(stderr, "native: a11y json bytes=%lu value=%.160s\n",
                (unsigned long) strlen(g_a11y_json),
                value ? value : "(none)");
        fflush(stderr);
    }
}

// Called by the Nax event loop whenever focus/anchor/caret change. Offsets are
// UTF-8 byte offsets (Nax's caret model); they are converted to UTF-16 units
// here because ITextRangeProvider addresses text in UTF-16 code units.
void nu_set_a11y_selection(const char *path, int byte_anchor, int byte_caret,
                           int active) {
    char current_path[256];
    char previous_path[256];
    int new_anchor = 0;
    int new_caret = 0;
    int changed = 0;
    int focus_changed = 0;
    nu_a11y_node_t *node;
    current_path[0] = 0;
    if (path) snprintf(current_path, sizeof(current_path), "%s", path);
    AcquireSRWLockExclusive(&g_a11y_lock);
    snprintf(previous_path, sizeof(previous_path), "%s", g_a11y_sel_path);
    node = a11y_find_path_locked(current_path);
    if (node) {
        new_anchor = utf8_to_utf16_units_between(node->value, 0, byte_anchor);
        new_caret = utf8_to_utf16_units_between(node->value, 0, byte_caret);
    }
    if (active && current_path[0] && strcmp(previous_path, current_path) != 0) {
        focus_changed = 1;
    }
    if ((active ? 1 : 0) != g_a11y_sel_active ||
        strcmp(previous_path, current_path) != 0 ||
        new_anchor != g_a11y_sel_anchor || new_caret != g_a11y_sel_caret) {
        changed = 1;
    }
    snprintf(g_a11y_sel_path, sizeof(g_a11y_sel_path), "%s", current_path);
    g_a11y_sel_anchor = new_anchor;
    g_a11y_sel_caret = new_caret;
    g_a11y_sel_active = active ? 1 : 0;
    ReleaseSRWLockExclusive(&g_a11y_lock);
    if (focus_changed && g_uia_loaded && g_uia_raise_automation_event) {
        nu_uia_t *provider = uia_event_provider_for_path(current_path);
        if (provider) {
            g_uia_raise_automation_event((void *) &provider->simple,
                                         NU_UIA_EVENT_FOCUS_CHANGED);
            uia_release_object(provider);
        }
    }
    if (changed && current_path[0] && uia_supports_text_path(current_path)) {
        uia_raise_selection_event(current_path);
    }
}

static void set_clipboard_text(const char *text) {
    wchar_t wide[8192];
    int length;
    if (!text) return;
    length = utf8_to_utf16(text, wide, 8192);
    if (length <= 0) return;
    if (!OpenClipboard(g_hwnd)) return;
    EmptyClipboard();
    size_t bytes = ((size_t) length + 1U) * sizeof(wchar_t);
    HGLOBAL memory = GlobalAlloc(GMEM_MOVEABLE, bytes);
    if (memory) {
        void *target = GlobalLock(memory);
        if (target) {
            memcpy(target, wide, bytes);
            GlobalUnlock(memory);
            SetClipboardData(CF_UNICODETEXT, memory);
        } else {
            GlobalFree(memory);
        }
    }
    CloseClipboard();
}

void nu_set_clipboard(const char *text) {
    set_clipboard_text(text);
}

void nu_request_paste(void) {
    HANDLE handle;
    wchar_t *wide;
    char utf8[NU_EVENT_MAX_TEXT];
    int bytes;
    if (!OpenClipboard(g_hwnd)) return;
    handle = GetClipboardData(CF_UNICODETEXT);
    if (handle) {
        wide = (wchar_t *) GlobalLock(handle);
        if (wide) {
            bytes = WideCharToMultiByte(CP_UTF8, 0, wide, -1, utf8,
                                        sizeof(utf8), NULL, NULL);
            GlobalUnlock(handle);
            if (bytes > 1) event_push_paste(nui_focus_window_id(), utf8);
        }
    }
    CloseClipboard();
}

int nu_preedit_active(void) { return g_preedit_active; }
const char *nu_preedit_text(void) { return g_preedit_text; }
int nu_preedit_caret(void) { return g_preedit_caret; }
void nu_preedit_reset(void) {
    preedit_clear();
}
const char *nu_present_backend_name(void) { return backend_name(); }
const char *nu_present_backend_reason(void) {
    if (g_backend_d3d) return g_d3d.flip ? "d3d11-flip-model" : "d3d11-bitblt";
    return "gdi-dib";
}
int nu_metal_available(void) { return 0; }
int nu_reduce_motion(void) { return 0; }
void nu_set_spot(int x, int y) {
    g_ime_spot_x = x;
    g_ime_spot_y = y;
    g_ime_spot_valid = 1;
    ime_update_spot();
}
void nu_preedit_draw(int x, int y, int size, int caret_x, int text_w) {
    int ink = (31 << 16) | (35 << 8) | 43;
    if (!g_preedit_active || !g_preedit_text[0]) return;
    nu_text(x, y, g_preedit_text, size, 0, ink, 255);
    nu_line(x, y + size + 3, x + text_w, y + size + 3, ink, 255, 1);
    if (caret_x >= 0) nu_line(x + caret_x, y + 2, x + caret_x,
                              y + size + 2, ink, 255, 2);
}

int nu_window_close(int id) {
    HWND hwnd;
    nu_win32_window_t *window;
    if (id < 0 || id >= NU_MAX_WINDOWS) return 0;
    window = &g_windows[id];
    if (!window->used) return 0;
    g_active_window = id;
    hwnd = window->hwnd;
    window->destroying = 1;
    d3d_release();
    window->backend_d3d = 0;
    dib_free(&window->back);
    if (hwnd) DestroyWindow(hwnd);
    window->hwnd = NULL;
    window->used = 0;
    window->title[0] = 0;
    window->base_title[0] = 0;
    window->borderless = 0;
    window->fullscreen = 0;
    window->fullscreen_restore_valid = 0;
    memset(&window->fullscreen_restore, 0, sizeof(window->fullscreen_restore));
    window->destroying = 0;
    memset(g_key_tokens[id], 0, sizeof(g_key_tokens[id]));
    if (g_focus_window == id) g_focus_window = -1;
    if (g_active_window == id) {
        g_active_window = -1;
        for (int i = 0; i < NU_MAX_WINDOWS; i++) {
            if (g_windows[i].used && g_windows[i].hwnd) {
                g_active_window = i;
                break;
            }
        }
    }
    return 1;
}

void nu_quit(void) {
    nu_desktop_clear_tray();
    for (int i = 0; i < NU_MAX_WINDOWS; i++) {
        if (g_windows[i].used) nu_window_close(i);
    }
    g_queue_head = 0;
    g_queue_tail = 0;
    g_queue_count = 0;
    event_clear(&g_current);
}

void nu_close(void) {
    nu_desktop_clear_tray();
    for (int i = 0; i < NU_MAX_WINDOWS; i++) {
        if (g_windows[i].used) nu_window_close(i);
    }
    d3d_release();
    g_backend_d3d = 0;
    nu_dw_shutdown();
    dib_free(&g_back);
    dib_free(&g_snap);
    dib_free(&g_text_scratch);
    g_snapshot = 0;
    clip_reset();
    g_queue_head = 0;
    g_queue_tail = 0;
    g_queue_count = 0;
    event_clear(&g_current);
    g_preedit_active = 0;
    g_preedit_text[0] = 0;
    g_preedit_caret = 0;
    g_ime_spot_valid = 0;
    g_suppress_wm_chars = 0;
    g_suppress_wm_chars_deadline = 0;
    g_has_pending_high_surrogate = 0;
    a11y_node_free(&g_a11y_tree);
    g_a11y_tree_valid = 0;
    for (int i = 0; i < g_font_count; i++) {
        if (g_fonts[i].font) DeleteObject(g_fonts[i].font);
        g_fonts[i].font = NULL;
    }
    g_font_count = 0;
    if (g_metrics_dc) {
        if (g_metrics_previous) SelectObject(g_metrics_dc, g_metrics_previous);
        DeleteDC(g_metrics_dc);
        g_metrics_dc = NULL;
    }
    if (g_metrics_bitmap) {
        DeleteObject(g_metrics_bitmap);
        g_metrics_bitmap = NULL;
    }
    g_metrics_previous = NULL;
}
