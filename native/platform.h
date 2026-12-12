// Platform/backend capability contract shared by native builds.

#ifndef NAXUI_PLATFORM_H
#define NAXUI_PLATFORM_H

#ifdef __cplusplus
extern "C" {
#endif

const char *nu_backend_name(void);
int nu_backend_runtime_verified(void);

// Color emoji capability selected by the native text stack. The state is one
// of "color", "fallback", "monochrome", or "unavailable". `font` is the
// family selected for color glyphs (empty when none was found), and
// `font_path` is the fontconfig-reported file for runtime evidence.
const char *nu_color_emoji_state(void);
const char *nu_color_emoji_font(void);
const char *nu_color_emoji_font_path(void);

// Multi-window lifecycle. Window ids are stable, caller-assigned indices in
// [0, 15]. id 0 is the compatibility window used by nu_open(). Returning 1
// means the real OS window now exists; a backend must not report success for a
// window it did not create.
int nu_window_open(int id, int width, int height, const char *title);
int nu_window_close(int id);
int nu_window_focus(int id);
int nu_window_count(void);
int nu_window_exists(int id);
int nu_select_window(int id);
const char *nu_window_title(int id);
int nu_window_width(int id);
int nu_window_height(int id);

// Renderer primitive queue diagnostics. Resource ids are stable ABI. Counts
// are process-wide and cumulative; they are not reset when a frame is cleared.
// The first overflow for each resource writes one stderr line, and a process
// exit summary is emitted only when at least one primitive was dropped.
#define NAXUI_DROP_SHAPES 0
#define NAXUI_DROP_TEXTS 1
#define NAXUI_DROP_IMAGES 2
#define NAXUI_DROP_CLIPS 3
#define NAXUI_DROP_RESOURCE_COUNT 4

unsigned long ng_drop_count(int resource);
int ng_drop_capacity(int resource);
const char *ng_drop_resource_name(int resource);
void ng_drop_print(void);

unsigned long nu_gpu_drop_count(int resource);
int nu_gpu_drop_capacity(int resource);
const char *nu_gpu_drop_resource_name(int resource);
void nu_gpu_drop_print(void);

// Window presentation state. Mode values are stable ABI. A backend returns 0
// from a setter when it cannot apply the request; callers must not treat that
// as success. Position is in logical screen pixels with a top-left origin.
#define NU_WINDOW_MODE_RESTORED 0
#define NU_WINDOW_MODE_MAXIMIZED 1
#define NU_WINDOW_MODE_MINIMIZED 2
#define NU_WINDOW_MODE_FULLSCREEN 3

int nu_window_set_mode(int id, int mode);
int nu_window_mode(int id);
int nu_window_set_position(int id, int x, int y);
int nu_window_position_known(int id);
int nu_window_position_x(int id);
int nu_window_position_y(int id);
int nu_window_set_borderless(int id, int borderless);
int nu_window_borderless(int id);

// Monitor and DPI enumeration. Coordinates use a top-left origin. GTK and
// Cocoa currently report logical/application points; the DPI-aware Win32 path
// reports physical pixels until per-monitor V2 conversion is implemented.
// `scale_milli` is the platform scale factor times 1000 (1000 = 1x, 1500 =
// 1.5x, 2000 = 2x). Work areas exclude reserved desktop UI where the platform
// exposes it. A backend that cannot enumerate monitors returns 0 from
// nu_monitor_count(); callers must fail closed rather than invent a monitor.
// Invalid indices return 0 and nu_monitor_primary() returns -1.
#define NU_MONITOR_MAX 16
int nu_monitor_count(void);
int nu_monitor_primary(void);
int nu_monitor_x(int index);
int nu_monitor_y(int index);
int nu_monitor_width(int index);
int nu_monitor_height(int index);
int nu_monitor_work_x(int index);
int nu_monitor_work_y(int index);
int nu_monitor_work_width(int index);
int nu_monitor_work_height(int index);
int nu_monitor_scale_milli(int index);
int nu_window_monitor(int id);
int nu_window_scale_milli(int id);

int nu_event_window(void);
int nu_event_key(void);
int nu_event_shift(void);
int nu_event_ctrl(void);
int nu_event_alt(void);
int nu_event_meta(void);
int nu_event_repeat(void);
void nu_quit(void);

// Desktop shell services.  Service ids are stable across backends.
#define NU_DESKTOP_SERVICE_MENU 0
#define NU_DESKTOP_SERVICE_DIALOG 1
#define NU_DESKTOP_SERVICE_NOTIFICATION 2
#define NU_DESKTOP_SERVICE_HOTKEY 3
#define NU_DESKTOP_SERVICE_TRAY 4
#define NU_DESKTOP_SERVICE_DEEP_LINK 5
#define NU_DESKTOP_SERVICE_RECENT_DOCUMENTS 6
#define NU_DESKTOP_SERVICE_START_AT_LOGIN 7
#define NU_DESKTOP_SERVICE_SINGLE_INSTANCE 8
#define NU_DESKTOP_SERVICE_RELAUNCH 9
#define NU_DESKTOP_SERVICE_DOCK_MENU 10

// Menu kinds.
#define NU_DESKTOP_MENU_BAR 0
#define NU_DESKTOP_MENU_CONTEXT 1
#define NU_DESKTOP_MENU_TRAY 2
#define NU_DESKTOP_MENU_DOCK 3

int nu_desktop_supported(int service);
const char *nu_desktop_blocker(int service);

// The model is a tab-separated, depth-prefixed tree.  Returning 1 means the
// native menu was installed; 0 means the service is unsupported or the model
// was invalid.  Callers must not treat 0 as a silent success.
int nu_desktop_set_menu(int menu_kind, const char *model);
int nu_desktop_popup_context_menu(int x, int y);

int nu_desktop_open_file(const char *title, const char *extensions);
int nu_desktop_save_file(const char *title, const char *default_name,
                         const char *extensions);
const char *nu_desktop_last_path(void);
int nu_desktop_message(int kind, const char *title, const char *message,
                       const char *buttons);
int nu_desktop_message_result(void);

int nu_desktop_notify(const char *title, const char *body);

int nu_desktop_hotkey_register(int primary, int ctrl, int alt, int shift,
                               int command, int key_code, int token);
int nu_desktop_hotkey_unregister(int token);
int nu_desktop_hotkey_count(void);

// Tray / menu-bar.  The model uses the same tab-separated menu format as
// nu_desktop_set_menu.  Returning 1 means a real platform tray item exists.
// Tray menu callbacks use the normal desktop event path (event code 11) and
// carry the active window id; native Show/Hide/Quit items use reserved tags
// -1/-2/-3.  Show/hide/focus take an explicit window id and fail for a missing
// window instead of silently targeting id 0.
int nu_desktop_tray_supported(void);
const char *nu_desktop_tray_blocker(void);
int nu_desktop_set_tray(const char *model);
int nu_desktop_clear_tray(void);
int nu_desktop_tray_active(void);
int nu_desktop_tray_show(int id);
int nu_desktop_tray_hide(int id);
int nu_desktop_tray_focus(int id);
int nu_desktop_tray_quit(void);

// Deep links.  take returns the next validated naxui: URL and clears it from
// the backend queue; an empty string means no pending link.  A link received
// while a window exists is also surfaced as event code 14.  Raw binaries
// without a bundle URL identity fail closed.
int nu_desktop_deep_link_supported(void);
const char *nu_desktop_deep_link_blocker(void);
const char *nu_desktop_take_deep_link(void);

// Recent documents.  Implementations must use the real OS recent-documents
// store; a Nax-only in-memory list is not a successful platform feature.
int nu_desktop_recent_documents_supported(void);
const char *nu_desktop_recent_documents_blocker(void);
int nu_desktop_note_recent_document(const char *path);
const char *nu_desktop_recent_documents(void);
int nu_desktop_clear_recent_documents(void);

// Start at login.  Enabling/disabling must be idempotent and reflect the real
// per-user OS registration state.
int nu_desktop_start_at_login_supported(void);
const char *nu_desktop_start_at_login_blocker(void);
int nu_desktop_start_at_login_enabled(void);
int nu_desktop_set_start_at_login(int enabled);

// Single instance and launch handoff. `nu_desktop_single_instance_start`
// returns error, primary, or secondary. The identity argument is optional;
// when empty the backend derives a bundle identifier, or a hash of the raw
// executable path. Secondary processes must forward every pending launch
// request with nu_desktop_single_instance_handoff, wait for the bounded ACK,
// and then exit 0. Open-file payloads are always absolute .naxdoc paths.
#define NU_DESKTOP_SINGLE_INSTANCE_ERROR 0
#define NU_DESKTOP_SINGLE_INSTANCE_PRIMARY 1
#define NU_DESKTOP_SINGLE_INSTANCE_SECONDARY 2
#define NU_DESKTOP_HANDOFF_ACTIVATE 0
#define NU_DESKTOP_HANDOFF_OPEN_FILE 1
#define NU_DESKTOP_HANDOFF_OPEN_URL 2

int nu_desktop_single_instance_supported(void);
const char *nu_desktop_single_instance_blocker(void);
int nu_desktop_single_instance_start(const char *identity);
const char *nu_desktop_single_instance_state(void);
int nu_desktop_single_instance_handoff(int kind, const char *value);
const char *nu_desktop_take_open_file(void);
const char *nu_desktop_open_file_error(void);
int nu_desktop_open_file_pending(void);
const char *nu_desktop_take_activate(void);
int nu_desktop_activate_pending(void);

// Quit interception. The Nax layer arms the guard only while documents are
// dirty. A guarded terminate returns NSTerminateCancel, queues event 22 once,
// and stays alive until the Nax layer explicitly allows or cancels the pending
// request. Force-kill and system forced termination cannot be intercepted.
int nu_desktop_set_quit_guard(int armed);
int nu_desktop_quit_guard_armed(void);
int nu_desktop_quit_request(void);
int nu_desktop_quit_pending(void);
int nu_desktop_quit_allow(void);
int nu_desktop_quit_cancel_pending(void);

// Relaunch accepts a newline-separated argument list. The backend waits for
// the current PID to exit before starting the replacement and must not leave
// two primary instances running. Returns 1 after the helper is scheduled and
// termination is requested; 0 fails closed with relaunch_blocker().
int nu_desktop_relaunch(const char *arguments);
const char *nu_desktop_relaunch_blocker(void);

// Native Dock menu. The model uses the same tab-separated format and callback
// tokens as other menus. macOS exposes it through applicationDockMenu:.
int nu_desktop_dock_menu_supported(void);
const char *nu_desktop_dock_menu_blocker(void);

// Native event codes shared with the Nax event loop.
// Modifier contract: ctrl is the Control key; meta is the platform Meta key
// (Super/Mod4, macOS Command, or Windows Win). repeat is true only for an
// auto-repeated key-down and always false for key-up.
#define NU_EVENT_DEEP_LINK 14
#define NU_EVENT_QUIT 15
#define NU_EVENT_POINTER_MOVE 16
#define NU_EVENT_POINTER_LEAVE 17
#define NU_EVENT_POINTER_BLUR 18
#define NU_EVENT_OPEN_FILE 19
#define NU_EVENT_OPEN_URL 20
#define NU_EVENT_ACTIVATE 21
#define NU_EVENT_QUIT_CANCEL 22
#define NU_EVENT_KEY_UP 23

#ifdef __cplusplus
}
#endif

#endif
