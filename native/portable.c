// Portable ABI scaffold for non-Linux builds.
//
// This file keeps every nu_* symbol linkable and makes the missing native
// window/GPU backend explicit at runtime. It is a compile-time scaffold, not a
// window backend. Linux uses shim.c + gl.c, Windows uses win32.c, and macOS uses
// macos.m.

#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "platform.h"

// Nax's linker statically pulls glibc pieces that reference this crtbegin
// symbol; the native/GPU/WebView shims provide the same definition.
void *__dso_handle = 0;

static int g_preedit_active = 0;
static char g_preedit[512] = "";
static int g_preedit_caret = 0;

int nu_open(int w, int h, const char *title) {
    fprintf(stderr, "native: %s is a compile-time scaffold; no window backend on this host\n",
            "portable");
    (void) w;
    (void) h;
    (void) title;
    return 0;
}

int nu_window_open(int id, int width, int height, const char *title) {
    if (id < 0 || id >= 16) {
        fprintf(stderr,
                "native: portable scaffold rejects window id %d; ids must be in [0,15]\n",
                id);
        return 0;
    }
    fprintf(stderr,
            "native: portable scaffold cannot create window id %d (%dx%d, title=%s); "
            "no Cocoa, Win32, or GTK window backend is linked on this host\n",
            id, width, height, title ? title : "NaxUI");
    return 0;
}

int nu_window_close(int id) { (void) id; return 0; }
int nu_window_focus(int id) { (void) id; return 0; }
int nu_window_count(void) { return 0; }
int nu_window_exists(int id) { (void) id; return 0; }
int nu_select_window(int id) { (void) id; return 0; }
const char *nu_window_title(int id) { (void) id; return ""; }
int nu_window_width(int id) { (void) id; return 0; }
int nu_window_height(int id) { (void) id; return 0; }
int nu_window_set_mode(int id, int mode) { (void) id; (void) mode; return 0; }
int nu_window_mode(int id) { (void) id; return -1; }
int nu_window_set_position(int id, int x, int y) {
    (void) id; (void) x; (void) y; return 0;
}
int nu_window_position_known(int id) { (void) id; return 0; }
int nu_window_position_x(int id) { (void) id; return 0; }
int nu_window_position_y(int id) { (void) id; return 0; }
int nu_window_set_borderless(int id, int borderless) {
    (void) id; (void) borderless; return 0;
}
int nu_window_borderless(int id) { (void) id; return -1; }
int nu_monitor_count(void) { return 0; }
int nu_monitor_primary(void) { return -1; }
int nu_monitor_x(int index) { (void) index; return 0; }
int nu_monitor_y(int index) { (void) index; return 0; }
int nu_monitor_width(int index) { (void) index; return 0; }
int nu_monitor_height(int index) { (void) index; return 0; }
int nu_monitor_work_x(int index) { (void) index; return 0; }
int nu_monitor_work_y(int index) { (void) index; return 0; }
int nu_monitor_work_width(int index) { (void) index; return 0; }
int nu_monitor_work_height(int index) { (void) index; return 0; }
int nu_monitor_scale_milli(int index) { (void) index; return 0; }
int nu_window_monitor(int id) { (void) id; return -1; }
int nu_window_scale_milli(int id) { (void) id; return 0; }
int nu_event_window(void) { return -1; }
void nu_quit(void) {}

int nu_snapshot_begin(int w, int h) {
    (void) w;
    (void) h;
    return 0;
}

int nu_snapshot_end(const char *path) {
    (void) path;
    return 1;
}

void nu_clear(int w, int h, int rgb) { (void) w; (void) h; (void) rgb; }
void nu_rect(int x, int y, int w, int h, int rgb, int alpha, int radius) {
    (void) x; (void) y; (void) w; (void) h; (void) rgb; (void) alpha; (void) radius;
}
void nu_stroke(int x, int y, int w, int h, int rgb, int alpha, int radius, int width) {
    (void) x; (void) y; (void) w; (void) h; (void) rgb; (void) alpha;
    (void) radius; (void) width;
}
void nu_line(int x1, int y1, int x2, int y2, int rgb, int alpha, int width) {
    (void) x1; (void) y1; (void) x2; (void) y2; (void) rgb; (void) alpha; (void) width;
}
void nu_text(int x, int y, const char *text, int size, int bold, int rgb, int alpha) {
    (void) x; (void) y; (void) text; (void) size; (void) bold; (void) rgb; (void) alpha;
}

int nu_text_styled(int x, int y, const char *text, int size, int bold,
                   int italic, int rgb, int alpha) {
    (void) x; (void) y; (void) text; (void) size; (void) bold;
    (void) italic; (void) rgb; (void) alpha;
    return 0;
}

void nu_flush_text(void) {}

int nu_image(int x, int y, int w, int h, const char *path, int opacity) {
    (void) x; (void) y; (void) w; (void) h; (void) path; (void) opacity;
    return 0;
}

int nu_svg(int x, int y, int w, int h, const char *commands, int opacity) {
    (void) x; (void) y; (void) w; (void) h; (void) commands; (void) opacity;
    return 0;
}

int nu_measure_text(const char *text, int size, int bold) {
    (void) bold;
    if (!text || size <= 0) return 0;
    int units = 0;
    for (int i = 0; text[i]; ) {
        unsigned char b = (unsigned char) text[i];
        if (b < 128) {
            units += 55;
            i += 1;
        } else if (b < 224) {
            units += 60;
            i += 2;
        } else if (b < 240) {
            units += 100;
            i += 3;
        } else {
            units += 100;
            i += 4;
        }
    }
    return units * size / 100;
}

int nu_measure_text_metric(const char *text, int size, int bold, int selector) {
    if (selector == 0) return nu_measure_text(text, size, bold);
    // The portable shim has no font engine, so there are no real ascent,
    // descent or cap values. Baseline and cap alignment must fail closed here
    // and let core keep the line box.
    return -1;
}

int nu_measure_text_styled(const char *text, int size, int bold, int italic,
                           int selector) {
    (void) italic;
    if (selector == 0) return nu_measure_text(text, size, bold);
    return -1;
}

void nu_push_clip(int x, int y, int w, int h) {
    (void) x; (void) y; (void) w; (void) h;
}
void nu_pop_clip(void) {}
void nu_push_transform(int center_x, int center_y, int translate_x, int translate_y,
                       int scale_milli, int rotate_milli) {
    (void) center_x; (void) center_y; (void) translate_x; (void) translate_y;
    (void) scale_milli; (void) rotate_milli;
}
void nu_pop_transform(void) {}
void nu_push_affine(int a, int b, int c, int d, int tx, int ty) {
    (void) a; (void) b; (void) c; (void) d; (void) tx; (void) ty;
}
void nu_pop_affine(void) {}
int nu_transform_supported(void) { return 0; }
void nu_present(void) {}
int nu_poll(void) { return 2; }

int nu_event_x(void) { return 0; }
int nu_event_y(void) { return 0; }
int nu_event_width(void) { return 0; }
int nu_event_height(void) { return 0; }
int nu_event_key(void) { return 0; }
const char *nu_event_text(void) { return ""; }
int nu_event_scroll(void) { return 0; }
int nu_event_scroll_x(void) { return 0; }
int nu_event_shift(void) { return 0; }
int nu_event_ctrl(void) { return 0; }
int nu_event_alt(void) { return 0; }
int nu_event_meta(void) { return 0; }
int nu_event_repeat(void) { return 0; }
void nu_resize(int w, int h) { (void) w; (void) h; }

void nu_set_a11y_json(const char *json) { (void) json; }
void nu_set_a11y_selection(const char *path, int byte_anchor, int byte_caret,
                           int active) {
    (void) path;
    (void) byte_anchor;
    (void) byte_caret;
    (void) active;
}
void nu_set_clipboard(const char *text) { (void) text; }
void nu_request_paste(void) {}
int nu_preedit_active(void) { return g_preedit_active; }
const char *nu_preedit_text(void) { return g_preedit; }
int nu_preedit_caret(void) { return g_preedit_caret; }
void nu_set_spot(int x, int y) { (void) x; (void) y; }
void nu_preedit_draw(int x, int y, int size, int caret_x, int text_w) {
    (void) x; (void) y; (void) size; (void) caret_x; (void) text_w;
}
void nu_preedit_reset(void) {
    g_preedit_active = 0;
    g_preedit[0] = 0;
    g_preedit_caret = 0;
}
const char *nu_present_backend_name(void) { return "portable-stub"; }
const char *nu_present_backend_reason(void) { return "scaffold"; }
int nu_metal_available(void) { return 0; }
int nu_reduce_motion(void) { return 0; }
void nu_close(void) {
    g_preedit_active = 0;
    g_preedit[0] = 0;
    g_preedit_caret = 0;
}

int nu_desktop_supported(int service) {
    (void) service;
    return 0;
}

const char *nu_desktop_blocker(int service) {
    switch (service) {
        case NU_DESKTOP_SERVICE_MENU:
            return "the portable scaffold has no native menu backend";
        case NU_DESKTOP_SERVICE_DIALOG:
            return "the portable scaffold has no native dialog backend";
        case NU_DESKTOP_SERVICE_NOTIFICATION:
            return "the portable scaffold has no native notification backend";
        case NU_DESKTOP_SERVICE_HOTKEY:
            return "the portable scaffold has no native global shortcut backend";
        case NU_DESKTOP_SERVICE_TRAY:
            return "the portable scaffold has no NSStatusItem or "
                   "Shell_NotifyIconW tray backend";
        case NU_DESKTOP_SERVICE_DEEP_LINK:
            return "the portable scaffold has no packaged URL handler or "
                   "LaunchServices/running-instance deep-link backend";
        case NU_DESKTOP_SERVICE_RECENT_DOCUMENTS:
            return "the portable scaffold has no native recent-documents "
                   "store backend";
        case NU_DESKTOP_SERVICE_START_AT_LOGIN:
            return "the portable scaffold has no per-user start-at-login "
                   "registration backend";
        case NU_DESKTOP_SERVICE_SINGLE_INSTANCE:
            return "the portable scaffold has no per-user instance lock or "
                   "typed local handoff socket";
        case NU_DESKTOP_SERVICE_RELAUNCH:
            return "the portable scaffold has no detached relaunch helper or "
                   "stable application identity";
        case NU_DESKTOP_SERVICE_DOCK_MENU:
            return "the portable scaffold has no Dock menu or launcher-actions "
                   "backend";
        default:
            return "unknown desktop service";
    }
}

int nu_desktop_set_menu(int menu_kind, const char *model) {
    (void) menu_kind;
    (void) model;
    return 0;
}

int nu_desktop_popup_context_menu(int x, int y) {
    (void) x;
    (void) y;
    return 0;
}

int nu_desktop_open_file(const char *title, const char *extensions) {
    (void) title;
    (void) extensions;
    return 0;
}

int nu_desktop_save_file(const char *title, const char *default_name,
                         const char *extensions) {
    (void) title;
    (void) default_name;
    (void) extensions;
    return 0;
}

const char *nu_desktop_last_path(void) {
    return "";
}

int nu_desktop_message(int kind, const char *title, const char *message,
                       const char *buttons) {
    (void) kind;
    (void) title;
    (void) message;
    (void) buttons;
    return -1;
}

int nu_desktop_message_result(void) {
    return -1;
}

int nu_desktop_notify(const char *title, const char *body) {
    (void) title;
    (void) body;
    return 0;
}

int nu_desktop_hotkey_register(int primary, int ctrl, int alt, int shift,
                               int command, int key_code, int token) {
    (void) primary;
    (void) ctrl;
    (void) alt;
    (void) shift;
    (void) command;
    (void) key_code;
    (void) token;
    return 0;
}

int nu_desktop_hotkey_unregister(int token) {
    (void) token;
    return 0;
}

int nu_desktop_hotkey_count(void) {
    return 0;
}

int nu_desktop_tray_supported(void) {
    return 0;
}

const char *nu_desktop_tray_blocker(void) {
    return nu_desktop_blocker(NU_DESKTOP_SERVICE_TRAY);
}

int nu_desktop_set_tray(const char *model) {
    (void) model;
    return 0;
}

int nu_desktop_clear_tray(void) {
    return 0;
}

int nu_desktop_tray_active(void) {
    return 0;
}

int nu_desktop_tray_show(int id) {
    (void) id;
    return 0;
}

int nu_desktop_tray_hide(int id) {
    (void) id;
    return 0;
}

int nu_desktop_tray_focus(int id) {
    (void) id;
    return 0;
}

int nu_desktop_tray_quit(void) {
    return 0;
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
