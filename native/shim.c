// NaxUI native backend shim: GTK3 window or X11 fallback, with Cairo/GL drawing.
// Cairo is used through its stable C ABI; this file intentionally avoids
// requiring cairo headers so it can build on minimal Linux containers.

#define _POSIX_C_SOURCE 200809L

#include <X11/Xlib.h>
#include <X11/Xutil.h>
#include <X11/Xatom.h>
#include <X11/keysym.h>
#include <dlfcn.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#include <wchar.h>
#include <locale.h>
#include <time.h>

#include "image.h"
#include "diagnostics.h"
#include "platform.h"
#include "transform.h"

typedef struct _cairo cairo_t;
typedef struct _cairo_surface cairo_surface_t;
typedef struct {
    double xx, yx, xy, yy, x0, y0;
} cairo_matrix_t;

extern cairo_t *cairo_create(cairo_surface_t *);
extern void cairo_destroy(cairo_t *);
extern void cairo_surface_destroy(cairo_surface_t *);
extern cairo_surface_t *cairo_image_surface_create(int format, int width, int height);
extern cairo_surface_t *cairo_image_surface_create_for_data(unsigned char *data, int format,
                                                            int width, int height, int stride);
extern cairo_surface_t *cairo_xlib_surface_create(Display *dpy, Drawable drawable,
                                                 Visual *visual, int width, int height);
extern int cairo_surface_write_to_png(cairo_surface_t *surface, const char *filename);
extern void cairo_surface_flush(cairo_surface_t *surface);
extern void cairo_set_source_rgba(cairo_t *cr, double r, double g, double b, double a);
extern void cairo_paint(cairo_t *cr);
extern void cairo_rectangle(cairo_t *cr, double x, double y, double w, double h);
extern void cairo_fill(cairo_t *cr);
extern void cairo_arc(cairo_t *cr, double xc, double yc, double r, double a1, double a2);
extern void cairo_close_path(cairo_t *cr);
extern void cairo_set_line_width(cairo_t *cr, double width);
extern void cairo_set_line_cap(cairo_t *cr, int cap);
extern void cairo_stroke(cairo_t *cr);
extern void cairo_move_to(cairo_t *cr, double x, double y);
extern void cairo_line_to(cairo_t *cr, double x, double y);
extern void cairo_show_text(cairo_t *cr, const char *utf8);
extern void cairo_select_font_face(cairo_t *cr, const char *family, int slant, int weight);
extern void cairo_set_font_size(cairo_t *cr, double size);
extern void cairo_save(cairo_t *cr);
extern void cairo_restore(cairo_t *cr);
extern void cairo_transform(cairo_t *cr, const cairo_matrix_t *matrix);
extern void cairo_clip(cairo_t *cr);
extern void cairo_translate(cairo_t *cr, double x, double y);
extern void cairo_scale(cairo_t *cr, double sx, double sy);
extern void cairo_set_source_surface(cairo_t *cr, cairo_surface_t *surface,
                                     double x, double y);
extern void cairo_paint_with_alpha(cairo_t *cr, double alpha);
extern void cairo_surface_mark_dirty(cairo_surface_t *surface);

int ntx_measure_text(const char *text, int size, int bold);
void ntx_draw_text(cairo_t *cr, const char *text, int x, int y, int size, int bold,
                   int rgb, int alpha);
void ntx_draw_text_styled(cairo_t *cr, const char *text, int x, int y, int size,
                          int bold, int italic, int rgb, int alpha);

#define CAIRO_FORMAT_ARGB32 0
#define CAIRO_FONT_WEIGHT_NORMAL 0
#define CAIRO_FONT_WEIGHT_BOLD 1
#define CAIRO_FONT_SLANT_NORMAL 0
#define CAIRO_LINE_CAP_ROUND 1

// Windowed GPU renderer, implemented in gl.c. These calls are no-ops unless
// ng_open() successfully created an EGL window surface.
int ng_open(void *display, unsigned long window, int w, int h);
int ng_open_external(int w, int h, int desktop_gl);
int ng_select_window(int id);
void ng_clear(int rgb);
void ng_rect(int x, int y, int w, int h, int rgb, int alpha, int radius);
void ng_stroke(int x, int y, int w, int h, int rgb, int alpha, int radius, int width);
void ng_line(int x1, int y1, int x2, int y2, int rgb, int alpha, int width);
void ng_text(int x, int y, const char *text, int size, int bold, int rgb, int alpha);
int ng_text_styled(int x, int y, const char *text, int size, int bold, int italic,
                   int rgb, int alpha);
void ng_flush_text(void);
int ng_image(int x, int y, int w, int h, const char *path, int opacity);
void ng_resize(int w, int h);
void ng_push_clip(int x, int y, int w, int h);
void ng_pop_clip(void);
void ng_push_transform(int center_x, int center_y, int translate_x, int translate_y,
                       int scale_milli, int rotate_milli);
void ng_pop_transform(void);
void ng_push_affine(int a, int b, int c, int d, int tx, int ty);
void ng_pop_affine(void);
void ng_present(void);
void ng_close(void);

#ifdef NAXUI_GTK_A11Y
void *nax_gtk_area_new(void);
void nax_gtk_set_a11y_json(const char *json);
void nax_gtk_set_a11y_selection(const char *path, int byte_anchor,
                                int byte_caret, int active);
void nax_gtk_prepare_a11y(void);
#endif

static Display *g_dpy = NULL;
static Window g_win = 0;
static cairo_surface_t *g_surface = NULL;
static cairo_t *g_cr = NULL;
static int g_is_snapshot = 0;
static int g_use_gl = 0;
static int g_use_gtk = 0;

enum {
    NAXUI_LINUX_BACKEND_NONE = 0,
    NAXUI_LINUX_BACKEND_GTK3_GL = 1,
    NAXUI_LINUX_BACKEND_X11_EGL = 2,
    NAXUI_LINUX_BACKEND_X11_CAIRO = 3
};
static int g_linux_backend = NAXUI_LINUX_BACKEND_NONE;
static int g_cairo_transform_depth = 0;
static int g_event = 0;
static int g_event_x = 0;
static int g_event_y = 0;
static int g_event_width = 0;
static int g_event_height = 0;
static int g_event_key = 0;
static int g_event_scroll = 0;
static int g_event_scroll_x = 0;
static char g_event_text[65536];
static int g_event_shift = 0;
static int g_event_ctrl = 0;
static int g_event_alt = 0;
static int g_event_meta = 0;
static int g_event_repeat = 0;
static unsigned long g_last_key = 0;
static int g_last_key_down = 0;
static XIM g_im = NULL;
static XIC g_ic = NULL;

#define TEXT_MAX 65536
static char g_clipboard[TEXT_MAX];
static int g_clipboard_set = 0;
static int g_pending_paste = 0;
static Atom a_clipboard = 0;
static Atom a_utf8 = 0;
static Atom a_targets = 0;
static Atom a_prop = 0;
static Atom g_paste_target = 0;

static char g_preedit[512];
static int g_preedit_len = 0;
static int g_preedit_active = 0;
static int g_preedit_caret = 0;
static XPoint g_spot = {0, 0};
#ifdef NAXUI_TEST_HOOKS
static char g_test_preedit[512];
static int g_test_preedit_caret = 0;
static int g_test_preedit_enabled = 0;
#endif

static int utf8_bytes_at(const char *s, int chars);

// ---------------------------------------------------------------------------
// GTK3 + GtkGLArea window backend. GTK/GDK/GLib are dlopen'd so the native
// package still builds without development headers. The renderer is the same
// GLES2-compatible batch renderer as the X11 EGL path; only the context owner
// and input source change.
// ---------------------------------------------------------------------------

typedef int gboolean;
typedef int gint;
typedef unsigned int guint;
typedef unsigned long gulong;
typedef unsigned long GType;
typedef void *gpointer;
typedef void *GdkAtom;
typedef unsigned int GdkModifierType;
typedef unsigned int GdkEventMask;
typedef struct {
    int x, y, width, height;
} GdkRectangle;

// GTK3 GdkEventMask values. This shim dlopens GTK and therefore keeps the
// stable numeric ABI instead of requiring development headers.
#define NX_GDK_POINTER_MOTION_MASK 4u
#define NX_GDK_BUTTON_PRESS_MASK 256u
#define NX_GDK_KEY_PRESS_MASK 1024u
#define NX_GDK_KEY_RELEASE_MASK 2048u
#define NX_GDK_ENTER_NOTIFY_MASK 4096u
#define NX_GDK_LEAVE_NOTIFY_MASK 8192u

typedef gboolean (*PFN_gtk_init_check)(int *, char ***);
typedef void *(*PFN_gtk_window_new)(int);
typedef void (*PFN_gtk_window_set_title)(void *, const char *);
typedef void (*PFN_gtk_window_set_default_size)(void *, int, int);
typedef void (*PFN_gtk_container_add)(void *, void *);
typedef void (*PFN_gtk_widget_show_all)(void *);
typedef void (*PFN_gtk_widget_destroy)(void *);
typedef void (*PFN_gtk_widget_queue_draw)(void *);
typedef void (*PFN_gtk_widget_add_events)(void *, GdkEventMask);
typedef void (*PFN_gtk_widget_set_can_focus)(void *, gboolean);
typedef gboolean (*PFN_gtk_widget_grab_focus)(void *);
typedef void *(*PFN_gtk_widget_get_window)(void *);
typedef int (*PFN_gtk_widget_get_allocated_width)(void *);
typedef int (*PFN_gtk_widget_get_allocated_height)(void *);
typedef void (*PFN_gtk_window_present)(void *);
typedef void (*PFN_gtk_window_maximize)(void *);
typedef void (*PFN_gtk_window_unmaximize)(void *);
typedef void (*PFN_gtk_window_iconify)(void *);
typedef void (*PFN_gtk_window_deiconify)(void *);
typedef void (*PFN_gtk_window_fullscreen)(void *);
typedef void (*PFN_gtk_window_unfullscreen)(void *);
typedef void (*PFN_gtk_window_move)(void *, int, int);
typedef void (*PFN_gtk_window_get_position)(void *, int *, int *);
typedef void (*PFN_gtk_window_set_decorated)(void *, int);
typedef int (*PFN_gtk_window_get_decorated)(void *);
typedef int (*PFN_gtk_window_is_maximized)(void *);
typedef int (*PFN_gtk_events_pending)(void);
typedef int (*PFN_gtk_main_iteration_do)(int);
typedef void *(*PFN_gtk_gl_area_new)(void);
typedef void (*PFN_gtk_gl_area_set_has_depth_buffer)(void *, gboolean);
typedef void (*PFN_gtk_gl_area_make_current)(void *);
typedef void *(*PFN_gtk_gl_area_get_error)(void *);
typedef void *(*PFN_gtk_gl_area_get_context)(void *);
typedef void *(*PFN_gtk_im_multicontext_new)(void);
typedef void (*PFN_gtk_im_context_set_client_window)(void *, void *);
typedef gboolean (*PFN_gtk_im_context_filter_keypress)(void *, void *);
typedef void (*PFN_gtk_im_context_focus_in)(void *);
typedef void (*PFN_gtk_im_context_focus_out)(void *);
typedef void (*PFN_gtk_im_context_reset)(void *);
typedef void (*PFN_gtk_im_context_set_cursor_location)(void *, const GdkRectangle *);
typedef void (*PFN_gtk_im_context_get_preedit_string)(void *, char **, void **, int *);
typedef void *(*PFN_gtk_clipboard_get)(GdkAtom);
typedef void (*PFN_gtk_clipboard_set_text)(void *, const char *, int);
typedef void (*PFN_gtk_clipboard_request_text)(void *, void *, void *);
typedef GdkAtom (*PFN_gdk_atom_intern_static_string)(const char *);
typedef gboolean (*PFN_gdk_event_get_keyval)(const void *, guint *);
typedef gboolean (*PFN_gdk_event_get_state)(const void *, GdkModifierType *);
typedef gboolean (*PFN_gdk_event_get_button)(const void *, guint *);
typedef gboolean (*PFN_gdk_event_get_coords)(const void *, double *, double *);
typedef gboolean (*PFN_gdk_event_get_scroll_direction)(const void *, int *);
typedef gboolean (*PFN_gdk_event_get_scroll_deltas)(const void *, double *, double *);
typedef void *(*PFN_gdk_display_get_default)(void);
typedef const char *(*PFN_gdk_display_get_name)(void *);
typedef int (*PFN_gdk_display_get_n_monitors)(void *);
typedef void *(*PFN_gdk_display_get_monitor)(void *, int);
typedef void *(*PFN_gdk_display_get_monitor_at_window)(void *, void *);
typedef void (*PFN_gdk_monitor_get_geometry)(void *, GdkRectangle *);
typedef void (*PFN_gdk_monitor_get_workarea)(void *, GdkRectangle *);
typedef int (*PFN_gdk_monitor_get_scale_factor)(void *);
typedef int (*PFN_gdk_monitor_is_primary)(void *);
typedef gboolean (*PFN_gdk_window_get_origin)(void *, int *, int *);
typedef int (*PFN_gdk_window_get_state)(void *);
typedef int (*PFN_g_type_check_instance_is_a)(void *, GType);
typedef GType (*PFN_gdk_x11_display_get_type)(void);
typedef void *(*PFN_gdk_x11_display_get_xdisplay)(void *);
typedef unsigned long (*PFN_gdk_x11_window_get_xid)(void *);
typedef gulong (*PFN_g_signal_connect_data)(void *, const char *, void *, void *, void *, int);
#ifdef NAXUI_TEST_HOOKS
typedef void (*PFN_g_signal_emit_by_name)(void *, const char *, ...);
#endif
typedef void (*PFN_g_free)(void *);
typedef void (*PFN_g_object_unref)(void *);
typedef void *(*PFN_gtk_file_chooser_dialog_new)(const char *, void *, int,
                                                  const char *, ...);
typedef int (*PFN_gtk_dialog_run)(void *);
typedef char *(*PFN_gtk_file_chooser_get_filename)(void *);
typedef void (*PFN_gtk_file_chooser_set_current_name)(void *, const char *);
typedef void (*PFN_gtk_file_chooser_set_do_overwrite_confirmation)(void *, int);
typedef void (*PFN_gtk_file_chooser_set_select_multiple)(void *, int);
typedef void *(*PFN_gtk_file_filter_new)(void);
typedef void (*PFN_gtk_file_filter_set_name)(void *, const char *);
typedef void (*PFN_gtk_file_filter_add_pattern)(void *, const char *);
typedef void (*PFN_gtk_file_chooser_add_filter)(void *, void *);
typedef void (*PFN_gtk_file_chooser_set_filter)(void *, void *);
typedef void *(*PFN_gtk_message_dialog_new)(void *, int, int, int,
                                             const char *, ...);
typedef void *(*PFN_gtk_dialog_add_button)(void *, const char *, int);

// XRandR 1.5 monitor layout, loaded lazily so the X11/EGL and Cairo fallbacks
// do not gain a hard libXrandr link dependency. The struct mirrors
// XRRMonitorInfo; only the fields NaxUI consumes are declared.
typedef struct {
    unsigned long name;
    int primary;
    int automatic;
    int noutput;
    int x;
    int y;
    int width;
    int height;
    int mwidth;
    int mheight;
    void *outputs;
} nax_xrr_monitor_info_t;
typedef nax_xrr_monitor_info_t *(*PFN_XRRGetMonitors)(Display *, Window, int,
                                                      int *);
typedef void (*PFN_XRRFreeMonitors)(nax_xrr_monitor_info_t *);

static void *g_gtk_lib = NULL;
static void *g_gdk_lib = NULL;
static void *g_gobject_lib = NULL;
static void *g_glib_lib = NULL;
static void *g_xrandr_lib = NULL;
static PFN_XRRGetMonitors xrr_get_monitors;
static PFN_XRRFreeMonitors xrr_free_monitors;
static int g_xrandr_checked = 0;
static PFN_gtk_init_check gtk_init_check;
static PFN_gtk_window_new gtk_window_new;
static PFN_gtk_window_set_title gtk_window_set_title;
static PFN_gtk_window_set_default_size gtk_window_set_default_size;
static PFN_gtk_container_add gtk_container_add;
static PFN_gtk_widget_show_all gtk_widget_show_all;
static PFN_gtk_widget_destroy gtk_widget_destroy;
static PFN_gtk_widget_queue_draw gtk_widget_queue_draw;
static PFN_gtk_widget_add_events gtk_widget_add_events;
static PFN_gtk_widget_set_can_focus gtk_widget_set_can_focus;
static PFN_gtk_widget_grab_focus gtk_widget_grab_focus;
static PFN_gtk_widget_get_window gtk_widget_get_window;
static PFN_gtk_widget_get_allocated_width gtk_widget_get_allocated_width;
static PFN_gtk_widget_get_allocated_height gtk_widget_get_allocated_height;
static PFN_gtk_window_present gtk_window_present;
static PFN_gtk_window_maximize gtk_window_maximize;
static PFN_gtk_window_unmaximize gtk_window_unmaximize;
static PFN_gtk_window_iconify gtk_window_iconify;
static PFN_gtk_window_deiconify gtk_window_deiconify;
static PFN_gtk_window_fullscreen gtk_window_fullscreen;
static PFN_gtk_window_unfullscreen gtk_window_unfullscreen;
static PFN_gtk_window_move gtk_window_move;
static PFN_gtk_window_get_position gtk_window_get_position;
static PFN_gtk_window_set_decorated gtk_window_set_decorated;
static PFN_gtk_window_get_decorated gtk_window_get_decorated;
static PFN_gtk_window_is_maximized gtk_window_is_maximized;
static PFN_gtk_events_pending gtk_events_pending;
static PFN_gtk_main_iteration_do gtk_main_iteration_do;
static PFN_gtk_gl_area_new gtk_gl_area_new;
static PFN_gtk_gl_area_set_has_depth_buffer gtk_gl_area_set_has_depth_buffer;
static PFN_gtk_gl_area_make_current gtk_gl_area_make_current;
static PFN_gtk_gl_area_get_error gtk_gl_area_get_error;
static PFN_gtk_gl_area_get_context gtk_gl_area_get_context;
static PFN_gtk_im_multicontext_new gtk_im_multicontext_new;
static PFN_gtk_im_context_set_client_window gtk_im_context_set_client_window;
static PFN_gtk_im_context_filter_keypress gtk_im_context_filter_keypress;
static PFN_gtk_im_context_focus_in gtk_im_context_focus_in;
static PFN_gtk_im_context_focus_out gtk_im_context_focus_out;
static PFN_gtk_im_context_reset gtk_im_context_reset;
static PFN_gtk_im_context_set_cursor_location gtk_im_context_set_cursor_location;
static PFN_gtk_im_context_get_preedit_string gtk_im_context_get_preedit_string;
static PFN_gtk_clipboard_get gtk_clipboard_get;
static PFN_gtk_clipboard_set_text gtk_clipboard_set_text;
static PFN_gtk_clipboard_request_text gtk_clipboard_request_text;
static PFN_gdk_atom_intern_static_string gdk_atom_intern_static_string;
static PFN_gdk_event_get_keyval gdk_event_get_keyval;
static PFN_gdk_event_get_state gdk_event_get_state;
static PFN_gdk_event_get_button gdk_event_get_button;
static PFN_gdk_event_get_coords gdk_event_get_coords;
static PFN_gdk_event_get_scroll_direction gdk_event_get_scroll_direction;
static PFN_gdk_event_get_scroll_deltas gdk_event_get_scroll_deltas;
static PFN_gdk_display_get_default gdk_display_get_default;
static PFN_gdk_display_get_name gdk_display_get_name;
static PFN_gdk_display_get_n_monitors gdk_display_get_n_monitors;
static PFN_gdk_display_get_monitor gdk_display_get_monitor;
static PFN_gdk_display_get_monitor_at_window gdk_display_get_monitor_at_window;
static PFN_gdk_monitor_get_geometry gdk_monitor_get_geometry;
static PFN_gdk_monitor_get_workarea gdk_monitor_get_workarea;
static PFN_gdk_monitor_get_scale_factor gdk_monitor_get_scale_factor;
static PFN_gdk_monitor_is_primary gdk_monitor_is_primary;
static PFN_gdk_window_get_origin gdk_window_get_origin;
static PFN_gdk_window_get_state gdk_window_get_state;
static PFN_g_type_check_instance_is_a g_type_check_instance_is_a;
static PFN_gdk_x11_display_get_type gdk_x11_display_get_type;
static PFN_gdk_x11_display_get_xdisplay gdk_x11_display_get_xdisplay;
static PFN_gdk_x11_window_get_xid gdk_x11_window_get_xid;
static PFN_g_signal_connect_data g_signal_connect_data;
#ifdef NAXUI_TEST_HOOKS
static PFN_g_signal_emit_by_name g_signal_emit_by_name;
#endif
static PFN_g_free g_free;
static PFN_g_object_unref g_object_unref;
static PFN_gtk_file_chooser_dialog_new gtk_file_chooser_dialog_new;
static PFN_gtk_dialog_run gtk_dialog_run;
static PFN_gtk_file_chooser_get_filename gtk_file_chooser_get_filename;
static PFN_gtk_file_chooser_set_current_name gtk_file_chooser_set_current_name;
static PFN_gtk_file_chooser_set_do_overwrite_confirmation
    gtk_file_chooser_set_do_overwrite_confirmation;
static PFN_gtk_file_chooser_set_select_multiple
    gtk_file_chooser_set_select_multiple;
static PFN_gtk_file_filter_new gtk_file_filter_new;
static PFN_gtk_file_filter_set_name gtk_file_filter_set_name;
static PFN_gtk_file_filter_add_pattern gtk_file_filter_add_pattern;
static PFN_gtk_file_chooser_add_filter gtk_file_chooser_add_filter;
static PFN_gtk_file_chooser_set_filter gtk_file_chooser_set_filter;
static PFN_gtk_message_dialog_new gtk_message_dialog_new;
static PFN_gtk_dialog_add_button gtk_dialog_add_button;

#define NU_MAX_WINDOWS 16

typedef struct {
    int open;
    int gtk_active;
    void *gtk_window;
    void *gtk_area;
    void *gtk_im;
    int width;
    int height;
    char title[512];
    int mode;
    int borderless;
    int destroy_requested;
} nu_gtk_window_t;

static nu_gtk_window_t g_windows[NU_MAX_WINDOWS];
static int g_current_window = 0;
static int g_event_window = -1;
static int g_gtk_initialized = 0;
static int g_closing_window = -1;

#define g_gtk_active (g_windows[g_current_window].gtk_active)
#define g_gtk_window (g_windows[g_current_window].gtk_window)
#define g_gtk_area (g_windows[g_current_window].gtk_area)
#define g_gtk_im (g_windows[g_current_window].gtk_im)
#define g_window_title (g_windows[g_current_window].title)
#define g_width (g_windows[g_current_window].width)
#define g_height (g_windows[g_current_window].height)
static int g_window_count = 0;
static GdkAtom g_gtk_clipboard_atom = NULL;

static int nax_select_slot(int id) {
    if (id < 0 || id >= NU_MAX_WINDOWS) return 0;
    g_current_window = id;
    ng_select_window(id);
    return 1;
}

// Signal user_data must distinguish window 0 from NULL. Encode the id as
// id + 1 so every callback carries a non-null pointer; a NULL user_data then
// means "no window context" and must not silently select window 0.
static void *nax_window_signal_data(int id) {
    return (void *) (intptr_t) (id + 1);
}

// GTK signal user_data carries the window id. Select it before any callback
// touches g_gtk_* or the renderer's per-window queue. Selecting a window does
// not associate an event with it: render/size callbacks run independently and
// must not steal the routing id from a pending input event.
static int nax_enter_signal_window(void *data) {
    if (!data) return g_current_window;
    int id = (int) (intptr_t) data - 1;
    if (id >= 0 && id < NU_MAX_WINDOWS) {
        nax_select_slot(id);
    }
    return g_current_window;
}

static int nax_emit_signal_event(void *data, int event) {
    int id = nax_enter_signal_window(data);
    g_event_window = id;
    g_event = event;
    return id;
}

int nu_open(int w, int h, const char *title);
void nu_close(void);
static char g_a11y_json[65536];

#define NU_DESKTOP_PATH_MAX 4096
#define NU_DESKTOP_HOTKEY_MAX 16

typedef struct {
    int token;
    int used;
    unsigned int keycode;
    unsigned int modifiers;
} nu_desktop_hotkey_t;

static char g_desktop_last_path[NU_DESKTOP_PATH_MAX];
static int g_desktop_message_result = -1;
static nu_desktop_hotkey_t g_desktop_hotkeys[NU_DESKTOP_HOTKEY_MAX];
static Display *g_hotkey_dpy = NULL;
static Window g_hotkey_root = 0;
static int g_x_error = 0;

static int nax_x_error_handler(Display *display, XErrorEvent *event) {
    (void) display;
    (void) event;
    g_x_error = 1;
    return 1;
}

static int gtk_load_libs(void) {
    if (g_gtk_lib && g_gdk_lib && g_gobject_lib && g_glib_lib) return 1;
    g_gtk_lib = dlopen("libgtk-3.so.0", RTLD_NOW | RTLD_GLOBAL);
    if (!g_gtk_lib) return 0;
    g_gdk_lib = dlopen("libgdk-3.so.0", RTLD_NOW | RTLD_GLOBAL);
    if (!g_gdk_lib) return 0;
    g_gobject_lib = dlopen("libgobject-2.0.so.0", RTLD_NOW | RTLD_GLOBAL);
    if (!g_gobject_lib) return 0;
    g_glib_lib = dlopen("libglib-2.0.so.0", RTLD_NOW | RTLD_GLOBAL);
    if (!g_glib_lib) return 0;
#define GTK_SYM(lib, name) \
    do { *(void **) (&name) = dlsym(lib, #name); if (!name) return 0; } while (0)
    GTK_SYM(g_gtk_lib, gtk_init_check);
    GTK_SYM(g_gtk_lib, gtk_window_new);
    GTK_SYM(g_gtk_lib, gtk_window_set_title);
    GTK_SYM(g_gtk_lib, gtk_window_set_default_size);
    GTK_SYM(g_gtk_lib, gtk_container_add);
    GTK_SYM(g_gtk_lib, gtk_widget_show_all);
    GTK_SYM(g_gtk_lib, gtk_widget_destroy);
    GTK_SYM(g_gtk_lib, gtk_widget_queue_draw);
    GTK_SYM(g_gtk_lib, gtk_widget_add_events);
    GTK_SYM(g_gtk_lib, gtk_widget_set_can_focus);
    GTK_SYM(g_gtk_lib, gtk_widget_grab_focus);
    GTK_SYM(g_gtk_lib, gtk_widget_get_window);
    GTK_SYM(g_gtk_lib, gtk_widget_get_allocated_width);
    GTK_SYM(g_gtk_lib, gtk_widget_get_allocated_height);
    GTK_SYM(g_gtk_lib, gtk_window_present);
    GTK_SYM(g_gtk_lib, gtk_window_maximize);
    GTK_SYM(g_gtk_lib, gtk_window_unmaximize);
    GTK_SYM(g_gtk_lib, gtk_window_iconify);
    GTK_SYM(g_gtk_lib, gtk_window_deiconify);
    GTK_SYM(g_gtk_lib, gtk_window_fullscreen);
    GTK_SYM(g_gtk_lib, gtk_window_unfullscreen);
    GTK_SYM(g_gtk_lib, gtk_window_move);
    GTK_SYM(g_gtk_lib, gtk_window_get_position);
    GTK_SYM(g_gtk_lib, gtk_window_set_decorated);
    GTK_SYM(g_gtk_lib, gtk_window_get_decorated);
    gtk_window_is_maximized =
        (PFN_gtk_window_is_maximized) dlsym(g_gtk_lib,
                                            "gtk_window_is_maximized");
    GTK_SYM(g_gtk_lib, gtk_events_pending);
    GTK_SYM(g_gtk_lib, gtk_main_iteration_do);
    GTK_SYM(g_gtk_lib, gtk_gl_area_new);
    GTK_SYM(g_gtk_lib, gtk_gl_area_set_has_depth_buffer);
    GTK_SYM(g_gtk_lib, gtk_gl_area_make_current);
    GTK_SYM(g_gtk_lib, gtk_gl_area_get_error);
    gtk_gl_area_get_context =
        (PFN_gtk_gl_area_get_context) dlsym(g_gtk_lib, "gtk_gl_area_get_context");
    GTK_SYM(g_gtk_lib, gtk_im_multicontext_new);
    GTK_SYM(g_gtk_lib, gtk_im_context_set_client_window);
    GTK_SYM(g_gtk_lib, gtk_im_context_filter_keypress);
    GTK_SYM(g_gtk_lib, gtk_im_context_focus_in);
    GTK_SYM(g_gtk_lib, gtk_im_context_focus_out);
    GTK_SYM(g_gtk_lib, gtk_im_context_reset);
    GTK_SYM(g_gtk_lib, gtk_im_context_set_cursor_location);
    GTK_SYM(g_gtk_lib, gtk_im_context_get_preedit_string);
    GTK_SYM(g_gtk_lib, gtk_clipboard_get);
    GTK_SYM(g_gtk_lib, gtk_clipboard_set_text);
    GTK_SYM(g_gtk_lib, gtk_clipboard_request_text);
    GTK_SYM(g_gdk_lib, gdk_atom_intern_static_string);
    GTK_SYM(g_gdk_lib, gdk_event_get_keyval);
    GTK_SYM(g_gdk_lib, gdk_event_get_state);
    GTK_SYM(g_gdk_lib, gdk_event_get_button);
    GTK_SYM(g_gdk_lib, gdk_event_get_coords);
    GTK_SYM(g_gdk_lib, gdk_event_get_scroll_direction);
    GTK_SYM(g_gdk_lib, gdk_event_get_scroll_deltas);
    GTK_SYM(g_gdk_lib, gdk_display_get_default);
    GTK_SYM(g_gdk_lib, gdk_display_get_name);
    GTK_SYM(g_gdk_lib, gdk_window_get_origin);
    gdk_window_get_state =
        (PFN_gdk_window_get_state) dlsym(g_gdk_lib, "gdk_window_get_state");
    gdk_display_get_n_monitors =
        (PFN_gdk_display_get_n_monitors) dlsym(g_gdk_lib,
                                               "gdk_display_get_n_monitors");
    gdk_display_get_monitor =
        (PFN_gdk_display_get_monitor) dlsym(g_gdk_lib,
                                            "gdk_display_get_monitor");
    gdk_display_get_monitor_at_window =
        (PFN_gdk_display_get_monitor_at_window) dlsym(
            g_gdk_lib, "gdk_display_get_monitor_at_window");
    gdk_monitor_get_geometry =
        (PFN_gdk_monitor_get_geometry) dlsym(g_gdk_lib,
                                            "gdk_monitor_get_geometry");
    gdk_monitor_get_workarea =
        (PFN_gdk_monitor_get_workarea) dlsym(g_gdk_lib,
                                            "gdk_monitor_get_workarea");
    gdk_monitor_get_scale_factor =
        (PFN_gdk_monitor_get_scale_factor) dlsym(
            g_gdk_lib, "gdk_monitor_get_scale_factor");
    gdk_monitor_is_primary =
        (PFN_gdk_monitor_is_primary) dlsym(g_gdk_lib,
                                           "gdk_monitor_is_primary");
    GTK_SYM(g_gobject_lib, g_signal_connect_data);
    GTK_SYM(g_gobject_lib, g_object_unref);
    GTK_SYM(g_glib_lib, g_free);
    GTK_SYM(g_gtk_lib, gtk_file_chooser_dialog_new);
    GTK_SYM(g_gtk_lib, gtk_dialog_run);
    GTK_SYM(g_gtk_lib, gtk_file_chooser_get_filename);
    GTK_SYM(g_gtk_lib, gtk_file_chooser_set_current_name);
    GTK_SYM(g_gtk_lib, gtk_file_chooser_set_do_overwrite_confirmation);
    GTK_SYM(g_gtk_lib, gtk_file_chooser_set_select_multiple);
    GTK_SYM(g_gtk_lib, gtk_file_filter_new);
    GTK_SYM(g_gtk_lib, gtk_file_filter_set_name);
    GTK_SYM(g_gtk_lib, gtk_file_filter_add_pattern);
    GTK_SYM(g_gtk_lib, gtk_file_chooser_add_filter);
    GTK_SYM(g_gtk_lib, gtk_file_chooser_set_filter);
    GTK_SYM(g_gtk_lib, gtk_message_dialog_new);
    GTK_SYM(g_gtk_lib, gtk_dialog_add_button);
#undef GTK_SYM
    // X11-only GDK symbols are optional so Wayland-only GTK builds still load.
    g_type_check_instance_is_a =
        (PFN_g_type_check_instance_is_a) dlsym(g_gobject_lib,
                                               "g_type_check_instance_is_a");
    gdk_x11_display_get_type =
        (PFN_gdk_x11_display_get_type) dlsym(g_gdk_lib, "gdk_x11_display_get_type");
    gdk_x11_display_get_xdisplay =
        (PFN_gdk_x11_display_get_xdisplay) dlsym(g_gdk_lib,
                                                 "gdk_x11_display_get_xdisplay");
    gdk_x11_window_get_xid =
        (PFN_gdk_x11_window_get_xid) dlsym(g_gdk_lib, "gdk_x11_window_get_xid");
#ifdef NAXUI_TEST_HOOKS
    g_signal_emit_by_name =
        (PFN_g_signal_emit_by_name) dlsym(g_gobject_lib, "g_signal_emit_by_name");
#endif
    return 1;
}

static int nax_wayland_session(void) {
    const char *display = getenv("WAYLAND_DISPLAY");
    const char *session = getenv("XDG_SESSION_TYPE");
    if (display && display[0]) return 1;
    if (session && strcmp(session, "wayland") == 0) return 1;
    return 0;
}

static int nax_gtk_on_x11(void) {
    void *display;
    if (!g_gtk_active || !gdk_display_get_default || !g_type_check_instance_is_a ||
        !gdk_x11_display_get_type) {
        return 0;
    }
    display = gdk_display_get_default();
    if (!display) return 0;
    return g_type_check_instance_is_a(display, gdk_x11_display_get_type()) ? 1 : 0;
}

static int nax_hotkey_display_available(void) {
    Display *display;
    if (nax_wayland_session()) return 0;
    if (g_gtk_active && !nax_gtk_on_x11()) return 0;
    if (g_hotkey_dpy || g_dpy) return 1;
    display = XOpenDisplay(NULL);
    if (!display) return 0;
    XCloseDisplay(display);
    return 1;
}

static const char *nax_hotkey_blocker(void) {
    if (nax_wayland_session()) {
        return "Wayland global shortcuts require an XDG Desktop Portal "
               "GlobalShortcuts implementation; XGrabKey is X11-only";
    }
    if (g_gtk_active && !nax_gtk_on_x11()) {
        return "the GTK window is running on Wayland; XGrabKey is X11-only";
    }
    if (!nax_hotkey_display_available()) {
        return "X11 global shortcuts require an available DISPLAY";
    }
    return "";
}

static KeySym nax_hotkey_keysym(int key_code) {
    if (key_code >= 'a' && key_code <= 'z') {
        return XK_a + (key_code - 'a');
    }
    if (key_code >= 'A' && key_code <= 'Z') {
        return XK_a + (key_code - 'A');
    }
    if (key_code >= '0' && key_code <= '9') {
        return XK_0 + (key_code - '0');
    }
    switch (key_code) {
        case 1000: return XK_Left;
        case 1001: return XK_Right;
        case 1002: return XK_Up;
        case 1003: return XK_Down;
        case 1004: return XK_Home;
        case 1005: return XK_End;
        case 1006: return XK_Page_Up;
        case 1007: return XK_Page_Down;
        case 1008: return XK_Delete;
        case 1009: return XK_Escape;
        case 1010: return XK_Tab;
        case 1011: return XK_Return;
        case 1012: return XK_space;
        case 1013: return XK_BackSpace;
        default:
            break;
    }
    if (key_code >= 1100 && key_code <= 1119) {
        return XK_F1 + (key_code - 1100);
    }
    return 0;
}

static unsigned int nax_hotkey_modifiers(int primary, int ctrl, int alt,
                                          int shift, int command) {
    unsigned int modifiers = 0;
    if (primary || ctrl) modifiers |= ControlMask;
    if (command) modifiers |= Mod4Mask;
    if (alt) modifiers |= Mod1Mask;
    if (shift) modifiers |= ShiftMask;
    return modifiers;
}

static unsigned int nax_hotkey_state_mask(void) {
    return ShiftMask | ControlMask | Mod1Mask | Mod4Mask;
}

static void nax_hotkey_ungrab_variants(Display *display, Window root,
                                       unsigned int keycode,
                                       unsigned int modifiers) {
    static const unsigned int locks[] = {0, LockMask, Mod2Mask,
                                         LockMask | Mod2Mask};
    int i;
    for (i = 0; i < 4; i++) {
        XUngrabKey(display, (int) keycode, modifiers | locks[i], root);
    }
    XSync(display, False);
}

static void nax_hotkey_shutdown(void) {
    int i;
    if (g_hotkey_dpy) {
        for (i = 0; i < NU_DESKTOP_HOTKEY_MAX; i++) {
            if (g_desktop_hotkeys[i].used) {
                nax_hotkey_ungrab_variants(
                    g_hotkey_dpy, g_hotkey_root,
                    g_desktop_hotkeys[i].keycode,
                    g_desktop_hotkeys[i].modifiers);
                g_desktop_hotkeys[i].used = 0;
            }
        }
        XCloseDisplay(g_hotkey_dpy);
        g_hotkey_dpy = NULL;
    }
    g_hotkey_root = 0;
}

static int nax_hotkey_display(void) {
    if (g_hotkey_dpy) return 1;
    if (nax_wayland_session()) return 0;
    if (g_gtk_active && !nax_gtk_on_x11()) return 0;
    g_hotkey_dpy = XOpenDisplay(NULL);
    if (!g_hotkey_dpy) return 0;
    g_hotkey_root = DefaultRootWindow(g_hotkey_dpy);
    return 1;
}

static int nax_poll_hotkey_event(void) {
    if (!g_hotkey_dpy) return 0;
    while (XPending(g_hotkey_dpy) > 0) {
        XEvent event;
        unsigned int state;
        int i;
        XNextEvent(g_hotkey_dpy, &event);
        if (event.type != KeyPress) continue;
        state = event.xkey.state & nax_hotkey_state_mask();
        for (i = 0; i < NU_DESKTOP_HOTKEY_MAX; i++) {
            if (g_desktop_hotkeys[i].used &&
                g_desktop_hotkeys[i].keycode == event.xkey.keycode &&
                g_desktop_hotkeys[i].modifiers == state) {
                g_event_key = g_desktop_hotkeys[i].token;
                g_event_scroll = 2;
                return 1;
            }
        }
    }
    return 0;
}

static const char *nax_desktop_safe_text(const char *text,
                                          const char *fallback) {
    return text && text[0] ? text : fallback;
}

static void nax_gtk_add_extension_filter(void *dialog, const char *extensions) {
    void *filter;
    const char *at = extensions ? extensions : "";
    int added = 0;
    filter = gtk_file_filter_new();
    if (!filter) return;
    gtk_file_filter_set_name(filter, "Supported files");
    while (*at) {
        const char *start = at;
        const char *end;
        char pattern[256];
        int length;
        while (*at && *at != ',' && *at != ';' && *at != ' ') at++;
        end = at;
        while (start < end &&
               (*start == '.' || *start == '*' || *start == ' ')) {
            start++;
        }
        while (end > start && (end[-1] == ' ' || end[-1] == '\t')) end--;
        if (end > start) {
            length = (int) (end - start);
            if (length > 200) length = 200;
            snprintf(pattern, sizeof(pattern), "*.%.*s", length, start);
            gtk_file_filter_add_pattern(filter, pattern);
            added = 1;
        }
        while (*at == ',' || *at == ';' || *at == ' ') at++;
    }
    if (!added) gtk_file_filter_add_pattern(filter, "*.*");
    gtk_file_chooser_add_filter(dialog, filter);
    gtk_file_chooser_set_filter(dialog, filter);
}

static void nax_gtk_set_dialog_title(void *dialog, const char *title,
                                      const char *fallback) {
    if (!dialog) return;
    gtk_window_set_title(dialog, nax_desktop_safe_text(title, fallback));
}

static int nax_gtk_dialog_available(void) {
    return g_gtk_active && g_gtk_window && gtk_file_chooser_dialog_new &&
           gtk_dialog_run && gtk_file_chooser_get_filename &&
           gtk_file_chooser_set_current_name &&
           gtk_file_chooser_set_do_overwrite_confirmation &&
           gtk_file_chooser_set_select_multiple && gtk_file_filter_new &&
           gtk_file_filter_set_name && gtk_file_filter_add_pattern &&
           gtk_file_chooser_add_filter && gtk_file_chooser_set_filter &&
           gtk_message_dialog_new && gtk_dialog_add_button &&
           gtk_widget_destroy && gtk_window_set_title;
}

static char *nax_trim_copy(const char *text) {
    char *copy;
    char *start;
    char *end;
    if (!text) return NULL;
    copy = strdup(text);
    if (!copy) return NULL;
    start = copy;
    while (*start == ' ' || *start == '\t' || *start == '\r' ||
           *start == '\n') {
        start++;
    }
    if (start != copy) memmove(copy, start, strlen(start) + 1);
    end = copy + strlen(copy);
    while (end > copy && (end[-1] == ' ' || end[-1] == '\t' ||
                           end[-1] == '\r' || end[-1] == '\n')) {
        *--end = 0;
    }
    return copy;
}

int nu_desktop_supported(int service) {
    switch (service) {
        case NU_DESKTOP_SERVICE_MENU:
            return 0;
        case NU_DESKTOP_SERVICE_DIALOG:
            return nax_gtk_dialog_available() ? 1 : 0;
        case NU_DESKTOP_SERVICE_NOTIFICATION:
            return 0;
        case NU_DESKTOP_SERVICE_HOTKEY:
            return nax_hotkey_display_available() ? 1 : 0;
        case NU_DESKTOP_SERVICE_TRAY:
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
            return "Linux GTK menu bars and context menus are not implemented "
                   "in this backend; menu requests fail closed";
        case NU_DESKTOP_SERVICE_DIALOG:
            if (nax_gtk_dialog_available()) return "";
            return "GTK3 file and message dialogs require the GTK3 window "
                   "backend with an open native window";
        case NU_DESKTOP_SERVICE_NOTIFICATION:
            return "Linux notifications require an org.freedesktop.Notifications "
                   "D-Bus client and a portal/permission integration; this "
                   "shim does not implement that backend";
        case NU_DESKTOP_SERVICE_HOTKEY:
            return nax_hotkey_blocker();
        case NU_DESKTOP_SERVICE_TRAY:
            return "Linux tray requires a GTK/AppIndicator bridge "
                   "(libayatana-appindicator3); this GTK/X11 shim has no "
                   "status-icon implementation, so tray requests fail closed";
        case NU_DESKTOP_SERVICE_DEEP_LINK:
            return "Linux URL deep links require a desktop entry with "
                   "MimeType=x-scheme-handler/naxui, a registered default "
                   "handler, and a running-instance handoff; this shim has no "
                   "such packaging or IPC path";
        case NU_DESKTOP_SERVICE_RECENT_DOCUMENTS:
            return "Linux recent documents require a GtkRecentManager bridge "
                   "to the real GTK recent-files store; this shim does not "
                   "expose or persist that store";
        case NU_DESKTOP_SERVICE_START_AT_LOGIN:
            return "Linux start-at-login requires a tested XDG autostart "
                   "entry with a verified disable and cleanup path; this shim "
                   "does not implement one";
        case NU_DESKTOP_SERVICE_SINGLE_INSTANCE:
            return "Linux single-instance handoff requires a packaged desktop "
                   "entry with %f/%u file and URL arguments plus a running-"
                   "instance XDG IPC path; this shim has neither packaging nor "
                   "a handoff channel";
        case NU_DESKTOP_SERVICE_RELAUNCH:
            return "Linux relaunch requires a packaged desktop entry or stable "
                   "executable identity and a verified detached wait-then-exec "
                   "helper; this shim does not implement one";
        case NU_DESKTOP_SERVICE_DOCK_MENU:
            return "Linux launcher actions require a real desktop entry "
                   "Actions= section and an XDG launcher backend; this shim "
                   "does not install or verify one";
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
    void *dialog;
    char *filename;
    int result = 0;
    if (!nax_gtk_dialog_available()) return 0;
    dialog = gtk_file_chooser_dialog_new(
        nax_desktop_safe_text(title, "Open File"), g_gtk_window,
        0 /* GTK_FILE_CHOOSER_ACTION_OPEN */,
        "Cancel", -6 /* GTK_RESPONSE_CANCEL */,
        "Open", -3 /* GTK_RESPONSE_ACCEPT */, NULL);
    if (!dialog) return 0;
    nax_gtk_set_dialog_title(dialog, title, "Open File");
    gtk_file_chooser_set_select_multiple(dialog, 0);
    nax_gtk_add_extension_filter(dialog, extensions);
    if (gtk_dialog_run(dialog) == -3 /* GTK_RESPONSE_ACCEPT */) {
        filename = gtk_file_chooser_get_filename(dialog);
        if (filename && filename[0]) {
            snprintf(g_desktop_last_path, sizeof(g_desktop_last_path), "%s",
                     filename);
            result = 1;
        }
        if (filename && g_free) g_free(filename);
    }
    if (!result) g_desktop_last_path[0] = 0;
    gtk_widget_destroy(dialog);
    return result;
}

int nu_desktop_save_file(const char *title, const char *default_name,
                         const char *extensions) {
    void *dialog;
    char *filename;
    int result = 0;
    if (!nax_gtk_dialog_available()) return 0;
    dialog = gtk_file_chooser_dialog_new(
        nax_desktop_safe_text(title, "Save File"), g_gtk_window,
        1 /* GTK_FILE_CHOOSER_ACTION_SAVE */,
        "Cancel", -6 /* GTK_RESPONSE_CANCEL */,
        "Save", -3 /* GTK_RESPONSE_ACCEPT */, NULL);
    if (!dialog) return 0;
    nax_gtk_set_dialog_title(dialog, title, "Save File");
    gtk_file_chooser_set_select_multiple(dialog, 0);
    gtk_file_chooser_set_do_overwrite_confirmation(dialog, 1);
    if (default_name && default_name[0]) {
        gtk_file_chooser_set_current_name(dialog, default_name);
    }
    nax_gtk_add_extension_filter(dialog, extensions);
    if (gtk_dialog_run(dialog) == -3 /* GTK_RESPONSE_ACCEPT */) {
        filename = gtk_file_chooser_get_filename(dialog);
        if (filename && filename[0]) {
            snprintf(g_desktop_last_path, sizeof(g_desktop_last_path), "%s",
                     filename);
            result = 1;
        }
        if (filename && g_free) g_free(filename);
    }
    if (!result) g_desktop_last_path[0] = 0;
    gtk_widget_destroy(dialog);
    return result;
}

const char *nu_desktop_last_path(void) {
    return g_desktop_last_path;
}

int nu_desktop_message(int kind, const char *title, const char *message,
                       const char *buttons) {
    void *dialog;
    char *copy;
    char *cursor;
    int count = 0;
    int response;
    int result = -1;
    int message_type = 0;
    if (!nax_gtk_dialog_available()) return -1;
    if (kind == 1) message_type = 1;
    else if (kind == 2) message_type = 3;
    else if (kind == 3) message_type = 2;
    dialog = gtk_message_dialog_new(
        g_gtk_window, 0, message_type,
        0 /* GTK_BUTTONS_NONE */, "%s",
        nax_desktop_safe_text(message, ""));
    if (!dialog) return -1;
    nax_gtk_set_dialog_title(dialog, title, "NaxUI");
    copy = strdup(buttons ? buttons : "");
    cursor = copy;
    while (copy && cursor) {
        char *newline = strchr(cursor, '\n');
        char *line;
        if (newline) *newline = 0;
        line = nax_trim_copy(cursor);
        if (line && line[0]) {
            gtk_dialog_add_button(dialog, line, 100 + count);
            count++;
        }
        if (line) free(line);
        cursor = newline ? newline + 1 : NULL;
    }
    if (copy) free(copy);
    if (count == 0) {
        gtk_dialog_add_button(dialog, "OK", 100);
        count = 1;
    }
    response = gtk_dialog_run(dialog);
    if (response >= 100 && response < 100 + count) {
        result = response - 100;
    }
    gtk_widget_destroy(dialog);
    g_desktop_message_result = result;
    return result;
}

int nu_desktop_message_result(void) {
    return g_desktop_message_result;
}

int nu_desktop_notify(const char *title, const char *body) {
    (void) title;
    (void) body;
    return 0;
}

int nu_desktop_hotkey_register(int primary, int ctrl, int alt, int shift,
                               int command, int key_code, int token) {
    KeySym keysym;
    unsigned int keycode;
    unsigned int modifiers;
    unsigned int locks[4] = {0, LockMask, Mod2Mask, LockMask | Mod2Mask};
    XErrorHandler old_handler;
    int i;
    int slot = -1;
    int grabbed = 0;
    if (token <= 0 || !nax_hotkey_display()) return 0;
    keysym = nax_hotkey_keysym(key_code);
    if (!keysym) return 0;
    keycode = XKeysymToKeycode(g_hotkey_dpy, keysym);
    if (!keycode) return 0;
    modifiers = nax_hotkey_modifiers(primary, ctrl, alt, shift, command);
    for (i = 0; i < NU_DESKTOP_HOTKEY_MAX; i++) {
        if (g_desktop_hotkeys[i].used &&
            g_desktop_hotkeys[i].token == token) {
            nax_hotkey_ungrab_variants(g_hotkey_dpy, g_hotkey_root,
                                       g_desktop_hotkeys[i].keycode,
                                       g_desktop_hotkeys[i].modifiers);
            g_desktop_hotkeys[i].used = 0;
        }
        if (!g_desktop_hotkeys[i].used && slot < 0) slot = i;
    }
    if (slot < 0) return 0;
    old_handler = XSetErrorHandler(nax_x_error_handler);
    g_x_error = 0;
    for (i = 0; i < 4; i++) {
        XGrabKey(g_hotkey_dpy, (int) keycode, modifiers | locks[i],
                 g_hotkey_root, False, GrabModeAsync, GrabModeAsync);
        XSync(g_hotkey_dpy, False);
        if (g_x_error) break;
        grabbed++;
    }
    XSetErrorHandler(old_handler);
    if (grabbed != 4) {
        nax_hotkey_ungrab_variants(g_hotkey_dpy, g_hotkey_root, keycode,
                                   modifiers);
        return 0;
    }
    g_desktop_hotkeys[slot].token = token;
    g_desktop_hotkeys[slot].used = 1;
    g_desktop_hotkeys[slot].keycode = keycode;
    g_desktop_hotkeys[slot].modifiers = modifiers;
    return 1;
}

int nu_desktop_hotkey_unregister(int token) {
    int i;
    for (i = 0; i < NU_DESKTOP_HOTKEY_MAX; i++) {
        if (g_desktop_hotkeys[i].used &&
            g_desktop_hotkeys[i].token == token) {
            nax_hotkey_ungrab_variants(g_hotkey_dpy, g_hotkey_root,
                                       g_desktop_hotkeys[i].keycode,
                                       g_desktop_hotkeys[i].modifiers);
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

static void gtk_copy_event_text(const char *text) {
    if (!text) {
        g_event_text[0] = 0;
        return;
    }
    int n = (int) strlen(text);
    if (n > (int) sizeof(g_event_text) - 1) n = (int) sizeof(g_event_text) - 1;
    memcpy(g_event_text, text, n);
    g_event_text[n] = 0;
}

static void gtk_clipboard_text_cb(void *clipboard, const char *text, void *data) {
    (void) clipboard;
    nax_enter_signal_window(data);
    if (!text) return;
    gtk_copy_event_text(text);
    nax_emit_signal_event(data, 6);
}

static void gtk_commit_cb(void *context, const char *text, void *data) {
    nax_enter_signal_window(data);
    if (!text || !text[0]) return;
    if (getenv("NAXUI_IME_TRACE")) {
        fprintf(stderr, "naxui-ime: commit text=%s bytes=%d\n", text,
                (int) strlen(text));
    }
    gtk_copy_event_text(text);
    g_preedit[0] = 0;
    g_preedit_len = 0;
    g_preedit_caret = 0;
    g_preedit_active = 0;
    nax_emit_signal_event(data, 4);
}

static void gtk_preedit_changed_cb(void *context, void *data) {
    nax_enter_signal_window(data);
    if (!context || !gtk_im_context_get_preedit_string) return;
#ifdef NAXUI_TEST_HOOKS
    if (g_test_preedit_enabled) {
        int n = (int) strlen(g_test_preedit);
        if (n > (int) sizeof(g_preedit) - 1) n = (int) sizeof(g_preedit) - 1;
        memcpy(g_preedit, g_test_preedit, n);
        g_preedit[n] = 0;
        g_preedit_len = n;
        g_preedit_caret = g_test_preedit_caret;
        if (g_preedit_caret > g_preedit_len) g_preedit_caret = g_preedit_len;
        g_preedit_active = n > 0 ? 1 : 0;
        return;
    }
#endif
    char *text = NULL;
    int cursor = 0;
    gtk_im_context_get_preedit_string(context, &text, NULL, &cursor);
    if (!text) {
        g_preedit[0] = 0;
        g_preedit_len = 0;
        g_preedit_caret = 0;
        g_preedit_active = 0;
        return;
    }
    int n = (int) strlen(text);
    if (n > (int) sizeof(g_preedit) - 1) n = (int) sizeof(g_preedit) - 1;
    memcpy(g_preedit, text, n);
    g_preedit[n] = 0;
    g_preedit_len = n;
    g_preedit_caret = utf8_bytes_at(g_preedit, cursor);
    g_preedit_active = n > 0 ? 1 : 0;
    if (getenv("NAXUI_IME_TRACE")) {
        fprintf(stderr, "naxui-ime: preedit active=%d text=%s caret=%d\n",
                g_preedit_active, g_preedit, g_preedit_caret);
    }
    if (g_free) g_free(text);
}

static gboolean gtk_draw_cb(void *area, void *cr, void *data) {
    (void) cr;
    nax_enter_signal_window(data);
    if (!area || !gtk_gl_area_make_current) return 0;
    if (gtk_gl_area_get_context && !gtk_gl_area_get_context(area)) {
        // GtkGLArea can emit render before realization; retry once the
        // widget owns a context instead of poisoning the GL error state.
        if (gtk_widget_queue_draw) gtk_widget_queue_draw(area);
        return 0;
    }
    gtk_gl_area_make_current(area);
    if (gtk_gl_area_get_error && gtk_gl_area_get_error(area)) {
        fprintf(stderr, "native: GtkGLArea context is not available\n");
        return 0;
    }
    ng_present();
    return 1;
}

// GDK keyvals and X11 KeySyms share the same numeric ABI. Returning zero
// means the key is text input (or unhandled) rather than a stable token.
static int nax_key_token(unsigned long key, int ctrl) {
    if (key == 0xff51) return 1001;
    if (key == 0xff53) return 1002;
    if (key == 0xff50) return 1003;
    if (key == 0xff57) return 1004;
    if (key == 0xff52) return 1005;
    if (key == 0xff54) return 1006;
    if (key == 0xff55) return 1008;
    if (key == 0xff56) return 1009;
    if (key == 0xffff) return 1007;
    if (key == 0xff08) return 8;
    if (key == 0xff09) return 9;
    if (key == 0xff1b) return 27;
    if (key == 0xff0d) return 13;
    if (ctrl && (key == 'a' || key == 'A')) return 1010;
    if (ctrl && (key == 'c' || key == 'C')) return 1020;
    if (ctrl && (key == 'x' || key == 'X')) return 1021;
    if (ctrl && (key == 'v' || key == 'V')) return 1022;
    return 0;
}

static gboolean gtk_key_event(void *event, void *data, int release) {
    if (!event) return 0;
    if (!release && g_gtk_im &&
        gtk_im_context_filter_keypress(g_gtk_im, event)) {
        return 1;
    }
    guint key = 0;
    GdkModifierType state = 0;
    if (!gdk_event_get_keyval(event, &key)) return 0;
    if (gdk_event_get_state) gdk_event_get_state(event, &state);
    g_event_shift = (state & 1) ? 1 : 0;
    g_event_ctrl = (state & 4) ? 1 : 0;
    g_event_alt = (state & 8) ? 1 : 0;
    g_event_meta = (state & ((1u << 26) | (1u << 27) | (1u << 28))) ? 1 : 0;
    g_event_key = nax_key_token(key, g_event_ctrl);
    if (release) {
        g_event_repeat = 0;
        g_last_key = 0;
        g_last_key_down = 0;
        if (g_event_key == 0) return 0;
        nax_emit_signal_event(data, NU_EVENT_KEY_UP);
        return 1;
    }
    g_event_repeat = (g_last_key == key && g_last_key_down) ? 1 : 0;
    g_last_key = key;
    g_last_key_down = 1;
    if (g_event_key == 0) {
        g_event = 0;
        return 1;
    }
    nax_emit_signal_event(data, 3);
    return 1;
}

static gboolean gtk_key_cb(void *widget, void *event, void *data) {
    (void) widget;
    nax_enter_signal_window(data);
    return gtk_key_event(event, data, 0);
}

static gboolean gtk_key_release_cb(void *widget, void *event, void *data) {
    (void) widget;
    nax_enter_signal_window(data);
    return gtk_key_event(event, data, 1);
}

static gboolean gtk_button_cb(void *widget, void *event, void *data) {
    (void) widget;
    nax_enter_signal_window(data);
    if (!event) return 0;
    guint button = 0;
    double x = 0, y = 0;
    GdkModifierType state = 0;
    if (!gdk_event_get_button(event, &button)) return 0;
    if (gdk_event_get_coords) gdk_event_get_coords(event, &x, &y);
    if (gdk_event_get_state) gdk_event_get_state(event, &state);
    g_event_x = (int) x;
    g_event_y = (int) y;
    g_event_shift = (state & 1) ? 1 : 0;
    g_event_ctrl = (state & 4) ? 1 : 0;
    g_event_alt = (state & 8) ? 1 : 0;
    g_event_meta = (state & ((1u << 26) | (1u << 27) | (1u << 28))) ? 1 : 0;
    if (button == 1) {
        nax_emit_signal_event(data, 1);
        return 1;
    }
    if (button == 4 || button == 5) {
        nax_emit_signal_event(data, 5);
        g_event_scroll = button == 4 ? 40 : -40;
        return 1;
    }
    return 0;
}

static gboolean gtk_button_release_cb(void *widget, void *event, void *data) {
    (void) widget;
    nax_enter_signal_window(data);
    if (!event) return 0;
    guint button = 0;
    double x = 0, y = 0;
    GdkModifierType state = 0;
    if (!gdk_event_get_button(event, &button)) return 0;
    if (button != 1) return 0;
    if (gdk_event_get_coords) gdk_event_get_coords(event, &x, &y);
    if (gdk_event_get_state) gdk_event_get_state(event, &state);
    g_event_x = (int) x;
    g_event_y = (int) y;
    g_event_shift = (state & 1) ? 1 : 0;
    g_event_ctrl = (state & 4) ? 1 : 0;
    g_event_alt = (state & 8) ? 1 : 0;
    g_event_meta = (state & ((1u << 26) | (1u << 27) | (1u << 28))) ? 1 : 0;
    nax_emit_signal_event(data, 12);
    return 1;
}

static gboolean gtk_scroll_cb(void *widget, void *event, void *data) {
    (void) widget;
    nax_enter_signal_window(data);
    if (!event) return 0;
    double x = 0, y = 0;
    if (gdk_event_get_coords) gdk_event_get_coords(event, &x, &y);
    double dx = 0, dy = 0;
    int direction = 0;
    if (gdk_event_get_scroll_deltas && gdk_event_get_scroll_deltas(event, &dx, &dy) &&
        (dx != 0 || dy != 0)) {
        double amount = -dy * 40;
        if (amount == 0) amount = dx > 0 ? -40 : 40;
        g_event_scroll = (int) amount;
    } else if (gdk_event_get_scroll_direction &&
               gdk_event_get_scroll_direction(event, &direction)) {
        if (direction == 0) g_event_scroll = 40;
        else if (direction == 1) g_event_scroll = -40;
        else g_event_scroll = 0;
    } else {
        return 0;
    }
    nax_emit_signal_event(data, 5);
    g_event_x = (int) x;
    g_event_y = (int) y;
    g_event_shift = 0;
    g_event_ctrl = 0;
    g_event_alt = 0;
    g_event_meta = 0;
    return 1;
}

static gboolean gtk_motion_cb(void *widget, void *event, void *data) {
    double x = 0, y = 0;
    (void) widget;
    nax_enter_signal_window(data);
    if (!event) return 0;
    if (gdk_event_get_coords) gdk_event_get_coords(event, &x, &y);
    g_event_x = (int) x;
    g_event_y = (int) y;
    g_event_shift = 0;
    g_event_ctrl = 0;
    g_event_alt = 0;
    g_event_meta = 0;
    nax_emit_signal_event(data, NU_EVENT_POINTER_MOVE);
    return 1;
}

static gboolean gtk_enter_cb(void *widget, void *event, void *data) {
    return gtk_motion_cb(widget, event, data);
}

static gboolean gtk_leave_cb(void *widget, void *event, void *data) {
    (void) widget;
    (void) event;
    nax_enter_signal_window(data);
    nax_emit_signal_event(data, NU_EVENT_POINTER_LEAVE);
    return 1;
}

static void gtk_destroy_cb(void *widget, void *data) {
    (void) widget;
    int id = nax_enter_signal_window(data);
    g_windows[id].destroy_requested = 1;
    if (g_closing_window != id) nax_emit_signal_event(data, 2);
}

static void gtk_size_allocate_cb(void *widget, GdkRectangle *alloc, void *data) {
    (void) widget;
    nax_enter_signal_window(data);
    if (!alloc || alloc->width < 1 || alloc->height < 1) return;
    if (alloc->width == g_width && alloc->height == g_height) return;
    g_width = alloc->width;
    g_height = alloc->height;
    g_event_width = alloc->width;
    g_event_height = alloc->height;
    nax_emit_signal_event(data, 7);
}

static gboolean gtk_focus_in_cb(void *widget, void *event, void *data) {
    (void) widget;
    (void) event;
    nax_enter_signal_window(data);
    if (g_gtk_im) gtk_im_context_focus_in(g_gtk_im);
    return 0;
}

static gboolean gtk_focus_out_cb(void *widget, void *event, void *data) {
    (void) widget;
    (void) event;
    nax_enter_signal_window(data);
    if (g_gtk_im) gtk_im_context_focus_out(g_gtk_im);
    nax_emit_signal_event(data, NU_EVENT_POINTER_BLUR);
    return 0;
}

static gboolean gtk_delete_cb(void *widget, void *event, void *data) {
    (void) widget;
    (void) event;
    int id = nax_enter_signal_window(data);
    g_windows[id].destroy_requested = 1;
    if (g_closing_window != id) nax_emit_signal_event(data, 2);
    // Let NaxUI destroy the window from the main loop so the GL context can
    // be made current and its per-window resources released deterministically.
    return 1;
}

static int gtk_open(int w, int h, const char *title) {
    if (!gtk_load_libs()) {
        NAXUI_LOG_DEBUG("gtk", "GTK3 shared libraries are unavailable");
        return 0;
    }
    if (!g_gtk_initialized) {
        if (!gtk_init_check(NULL, NULL)) {
            NAXUI_LOG_ERROR("gtk", "gtk_init_check failed");
            fprintf(stderr, "native: GTK3 init failed\n");
            return 0;
        }
        g_gtk_initialized = 1;
    }
    g_gtk_im = gtk_im_multicontext_new();
    g_gtk_window = gtk_window_new(0);
    if (!g_gtk_window) {
        NAXUI_LOG_ERROR("gtk", "gtk_window_new returned NULL");
        return 0;
    }
#ifdef NAXUI_GTK_A11Y
    g_gtk_area = nax_gtk_area_new();
#else
    g_gtk_area = gtk_gl_area_new();
#endif
    if (!g_gtk_area) return 0;
    gtk_window_set_title(g_gtk_window, title ? title : "NaxUI");
    gtk_window_set_default_size(g_gtk_window, w, h);
    gtk_gl_area_set_has_depth_buffer(g_gtk_area, 0);
    gtk_widget_add_events(g_gtk_area,
                          NX_GDK_BUTTON_PRESS_MASK |
                          NX_GDK_KEY_PRESS_MASK |
                          NX_GDK_KEY_RELEASE_MASK |
                          NX_GDK_POINTER_MOTION_MASK |
                          NX_GDK_ENTER_NOTIFY_MASK |
                          NX_GDK_LEAVE_NOTIFY_MASK);
    gtk_widget_set_can_focus(g_gtk_area, 1);
    gtk_container_add(g_gtk_window, g_gtk_area);
    void *window_data = nax_window_signal_data(g_current_window);
    g_signal_connect_data(g_gtk_area, "render", (void *) gtk_draw_cb, window_data, NULL, 0);
    g_signal_connect_data(g_gtk_area, "key-press-event", (void *) gtk_key_cb, window_data, NULL, 0);
    g_signal_connect_data(g_gtk_area, "key-release-event", (void *) gtk_key_release_cb,
                          window_data, NULL, 0);
    g_signal_connect_data(g_gtk_area, "button-press-event", (void *) gtk_button_cb, window_data, NULL, 0);
    g_signal_connect_data(g_gtk_area, "button-release-event", (void *) gtk_button_release_cb, window_data, NULL, 0);
    g_signal_connect_data(g_gtk_area, "scroll-event", (void *) gtk_scroll_cb, window_data, NULL, 0);
    g_signal_connect_data(g_gtk_area, "motion-notify-event", (void *) gtk_motion_cb, window_data, NULL, 0);
    g_signal_connect_data(g_gtk_area, "enter-notify-event", (void *) gtk_enter_cb, window_data, NULL, 0);
    g_signal_connect_data(g_gtk_area, "leave-notify-event", (void *) gtk_leave_cb, window_data, NULL, 0);
    g_signal_connect_data(g_gtk_area, "size-allocate", (void *) gtk_size_allocate_cb, window_data, NULL, 0);
    g_signal_connect_data(g_gtk_area, "focus-in-event", (void *) gtk_focus_in_cb, window_data, NULL, 0);
    g_signal_connect_data(g_gtk_area, "focus-out-event", (void *) gtk_focus_out_cb, window_data, NULL, 0);
    g_signal_connect_data(g_gtk_window, "delete-event", (void *) gtk_delete_cb, window_data, NULL, 0);
    g_signal_connect_data(g_gtk_window, "destroy", (void *) gtk_destroy_cb, window_data, NULL, 0);
    if (g_gtk_im) {
        g_signal_connect_data(g_gtk_im, "commit", (void *) gtk_commit_cb,
                              window_data, NULL, 0);
        g_signal_connect_data(g_gtk_im, "preedit-changed",
                              (void *) gtk_preedit_changed_cb, window_data, NULL, 0);
    }
    gtk_widget_show_all(g_gtk_window);
    gtk_window_present(g_gtk_window);
#ifdef NAXUI_GTK_A11Y
    nax_gtk_prepare_a11y();
#endif
    gtk_widget_grab_focus(g_gtk_area);
    if (g_gtk_im) {
        void *gdk_window = gtk_widget_get_window(g_gtk_area);
        if (gdk_window) gtk_im_context_set_client_window(g_gtk_im, gdk_window);
        gtk_im_context_focus_in(g_gtk_im);
    }
    g_gtk_clipboard_atom = gdk_atom_intern_static_string("CLIPBOARD");
    g_gtk_active = 1;
    return 1;
}

// Nax links libc statically; this symbol is normally supplied by crtbegin.
#ifndef NAXUI_TEST_NO_DSO_HANDLE
void *__dso_handle = 0;
#endif

static void set_rgb(int rgb, int alpha) {
    double r = ((rgb >> 16) & 255) / 255.0;
    double g = ((rgb >> 8) & 255) / 255.0;
    double b = (rgb & 255) / 255.0;
    double a = alpha / 255.0;
    cairo_set_source_rgba(g_cr, r, g, b, a);
}

static void rounded_path(double x, double y, double w, double h, double r) {
    if (r <= 0) {
        cairo_rectangle(g_cr, x, y, w, h);
        return;
    }
    double maxr = w < h ? w / 2 : h / 2;
    if (r > maxr) r = maxr;
    cairo_move_to(g_cr, x + r, y);
    cairo_line_to(g_cr, x + w - r, y);
    cairo_arc(g_cr, x + w - r, y + r, r, -1.5707963267948966, 0);
    cairo_line_to(g_cr, x + w, y + h - r);
    cairo_arc(g_cr, x + w - r, y + h - r, r, 0, 1.5707963267948966);
    cairo_line_to(g_cr, x + r, y + h);
    cairo_arc(g_cr, x + r, y + h - r, r, 1.5707963267948966, 3.141592653589793);
    cairo_line_to(g_cr, x, y + r);
    cairo_arc(g_cr, x + r, y + r, r, 3.141592653589793, 4.71238898038469);
    cairo_close_path(g_cr);
}

// ---------------------------------------------------------------------------
// UTF-8 helpers shared by clipboard and XIM preedit handling.
// ---------------------------------------------------------------------------

static int utf8_bytes_at(const char *s, int chars) {
    int at = 0;
    int seen = 0;
    if (!s) return 0;
    while (s[at] != 0 && seen < chars) {
        unsigned char c = (unsigned char) s[at];
        int step = 1;
        if (c >= 0xF0) step = 4;
        else if (c >= 0xE0) step = 3;
        else if (c >= 0xC0) step = 2;
        if (s[at + step - 1] == 0) step = 1;
        at += step;
        seen += 1;
    }
    return at;
}

static int put_utf8(char *out, int at, unsigned int cp, int cap) {
    if (cp < 0x80) {
        if (at + 1 >= cap) return at;
        out[at++] = (char) cp;
    } else if (cp < 0x800) {
        if (at + 2 >= cap) return at;
        out[at++] = (char) (0xC0 | (cp >> 6));
        out[at++] = (char) (0x80 | (cp & 0x3F));
    } else if (cp < 0x10000) {
        if (at + 3 >= cap) return at;
        out[at++] = (char) (0xE0 | (cp >> 12));
        out[at++] = (char) (0x80 | ((cp >> 6) & 0x3F));
        out[at++] = (char) (0x80 | (cp & 0x3F));
    } else {
        if (at + 4 >= cap) return at;
        out[at++] = (char) (0xF0 | (cp >> 18));
        out[at++] = (char) (0x80 | ((cp >> 12) & 0x3F));
        out[at++] = (char) (0x80 | ((cp >> 6) & 0x3F));
        out[at++] = (char) (0x80 | (cp & 0x3F));
    }
    return at;
}

static int xim_text_utf8(XIMText *text, char *out, int cap) {
    if (!text || cap < 1) return 0;
    int n = 0;
    if (text->encoding_is_wchar) {
        for (int i = 0; i < text->length; ++i) {
            wchar_t wc = text->string.wide_char[i];
            if (wc == 0) break;
            n = put_utf8(out, n, (unsigned int) wc, cap);
        }
    } else {
        int len = text->length;
        if (len <= 0) len = (int) strlen(text->string.multi_byte);
        if (len > cap - 1) len = cap - 1;
        memcpy(out, text->string.multi_byte, len);
        n = len;
    }
    out[n] = 0;
    return n;
}

static void preedit_set(int first, int length, const char *add) {
    int start = utf8_bytes_at(g_preedit, first);
    int end = utf8_bytes_at(g_preedit, first + length);
    if (start > g_preedit_len) start = g_preedit_len;
    if (end > g_preedit_len) end = g_preedit_len;
    if (end < start) end = start;
    int add_len = add ? (int) strlen(add) : 0;
    int tail_len = g_preedit_len - end;
    int next_len = start + add_len + tail_len;
    if (next_len > (int) sizeof(g_preedit) - 1) next_len = (int) sizeof(g_preedit) - 1;
    if (start + add_len > (int) sizeof(g_preedit) - 1) {
        add_len = (int) sizeof(g_preedit) - 1 - start;
        if (add_len < 0) add_len = 0;
    }
    if (tail_len > (int) sizeof(g_preedit) - 1 - start - add_len) {
        tail_len = (int) sizeof(g_preedit) - 1 - start - add_len;
        if (tail_len < 0) tail_len = 0;
    }
    char tail[512];
    int copy_tail = tail_len;
    if (copy_tail > (int) sizeof(tail)) copy_tail = (int) sizeof(tail);
    if (copy_tail > 0) memcpy(tail, g_preedit + end, copy_tail);
    if (add_len > 0) memcpy(g_preedit + start, add, add_len);
    if (copy_tail > 0) memcpy(g_preedit + start + add_len, tail, copy_tail);
    g_preedit[start + add_len + copy_tail] = 0;
    g_preedit_len = start + add_len + copy_tail;
    if (g_preedit_caret > g_preedit_len) g_preedit_caret = g_preedit_len;
}

static void preedit_draw_cb(XIC ic, XPointer client, XPointer call) {
    (void) ic;
    (void) client;
    XIMPreeditDrawCallbackStruct *d = (XIMPreeditDrawCallbackStruct *) call;
    if (!d) return;
    if (!d->text) {
        g_preedit[0] = 0;
        g_preedit_len = 0;
        g_preedit_caret = 0;
        return;
    }
    char add[512];
    int n = xim_text_utf8(d->text, add, (int) sizeof(add));
    preedit_set(d->chg_first, d->chg_length, add);
    g_preedit_active = 1;
    if (n >= 0) {
        g_preedit_caret = g_preedit_len;
    }
}

static void preedit_caret_cb(XIC ic, XPointer client, XPointer call) {
    (void) ic;
    (void) client;
    XIMPreeditCaretCallbackStruct *d = (XIMPreeditCaretCallbackStruct *) call;
    if (!d) return;
    g_preedit_caret = utf8_bytes_at(g_preedit, d->position < 0 ? 0 : d->position);
    if (g_preedit_caret > g_preedit_len) g_preedit_caret = g_preedit_len;
}

static void preedit_start_cb(XIC ic, XPointer client, XPointer call) {
    (void) ic;
    (void) client;
    (void) call;
    g_preedit[0] = 0;
    g_preedit_len = 0;
    g_preedit_caret = 0;
    g_preedit_active = 1;
}

static void preedit_done_cb(XIC ic, XPointer client, XPointer call) {
    (void) ic;
    (void) client;
    (void) call;
    g_preedit[0] = 0;
    g_preedit_len = 0;
    g_preedit_caret = 0;
    g_preedit_active = 0;
}

static void status_start_cb(XIC ic, XPointer client, XPointer call) {
    (void) ic;
    (void) client;
    (void) call;
}

static void status_done_cb(XIC ic, XPointer client, XPointer call) {
    (void) ic;
    (void) client;
    (void) call;
}

static void update_spot(void) {
    if (!g_ic) return;
    XVaNestedList attrs = XVaCreateNestedList(0, XNSpotLocation, &g_spot, NULL);
    if (!attrs) return;
    XSetICValues(g_ic, XNPreeditAttributes, attrs, NULL);
    XFree(attrs);
}

void nu_set_spot(int x, int y) {
    g_spot.x = (short) x;
    g_spot.y = (short) y;
    if (g_gtk_active && g_gtk_im && gtk_im_context_set_cursor_location) {
        GdkRectangle rect = {x, y, 1, 24};
        gtk_im_context_set_cursor_location(g_gtk_im, &rect);
    }
    update_spot();
}

int nu_preedit_active(void) { return g_preedit_active; }
const char *nu_preedit_text(void) { return g_preedit; }
int nu_preedit_caret(void) { return g_preedit_caret; }
void nu_preedit_reset(void) {
    g_preedit[0] = 0;
    g_preedit_len = 0;
    g_preedit_caret = 0;
    g_preedit_active = 0;
}

void nu_preedit_draw(int x, int y, int size, int caret_x, int text_w) {
    if (g_use_gl && !g_is_snapshot && g_preedit_active && g_preedit_len > 0) {
        int ink = 31 << 16 | 35 << 8 | 43;
        ng_text(x, y, g_preedit, size, 0, ink, 255);
        ng_line(x, y + size + 3, x + text_w, y + size + 3, ink, 255, 1);
        if (caret_x >= 0) {
            ng_line(x + caret_x, y + 2, x + caret_x, y + size + 2, ink, 255, 2);
        }
        return;
    }
    if (!g_cr || !g_preedit_active || g_preedit_len == 0) return;
    ntx_draw_text(g_cr, g_preedit, x, y, size, 0, 31 << 16 | 35 << 8 | 43, 255);
    cairo_set_line_width(g_cr, 1);
    cairo_move_to(g_cr, x, y + size + 3);
    cairo_line_to(g_cr, x + text_w, y + size + 3);
    cairo_stroke(g_cr);
    if (caret_x >= 0) {
        cairo_set_line_width(g_cr, 2);
        cairo_move_to(g_cr, x + caret_x, y + 2);
        cairo_line_to(g_cr, x + caret_x, y + size + 2);
        cairo_stroke(g_cr);
    }
}

const char *nu_linux_active_backend_name(void) {
    if (g_linux_backend == NAXUI_LINUX_BACKEND_GTK3_GL) {
        return "linux-gtk3-opengl";
    }
    if (g_linux_backend == NAXUI_LINUX_BACKEND_X11_EGL) {
        return "linux-x11-egl";
    }
    if (g_linux_backend == NAXUI_LINUX_BACKEND_X11_CAIRO) {
        return "linux-x11-cairo";
    }
    return "linux-unopened";
}

int nu_linux_backend_runtime_verified(void) {
    return g_linux_backend != NAXUI_LINUX_BACKEND_NONE;
}

const char *nu_present_backend_name(void) {
    if (g_linux_backend == NAXUI_LINUX_BACKEND_GTK3_GL) {
        return "gtk3-opengl";
    }
    if (g_linux_backend == NAXUI_LINUX_BACKEND_X11_EGL) {
        return "x11-egl";
    }
    if (g_linux_backend == NAXUI_LINUX_BACKEND_X11_CAIRO) {
        return "x11-cairo";
    }
    return "none";
}

const char *nu_present_backend_reason(void) {
    if (g_linux_backend == NAXUI_LINUX_BACKEND_GTK3_GL) {
        return "gl-pbuffer";
    }
    if (g_linux_backend == NAXUI_LINUX_BACKEND_X11_EGL) {
        return "egl-window";
    }
    if (g_linux_backend == NAXUI_LINUX_BACKEND_X11_CAIRO) {
        return "cairo-fallback";
    }
    return "unopened";
}

int nu_metal_available(void) { return 0; }

int nu_reduce_motion(void) { return 0; }

#ifdef NAXUI_TEST_HOOKS
// Test-only hooks compiled into a separate probe binary. They exercise the
// real GtkIMContext signal connections; the marked text is forced because this
// host has no input-method engine that can generate a candidate composition.
void naxui_test_ime_force_preedit(const char *text, int caret_chars) {
    if (!text) text = "";
    int n = (int) strlen(text);
    if (n > (int) sizeof(g_test_preedit) - 1) n = (int) sizeof(g_test_preedit) - 1;
    memcpy(g_test_preedit, text, n);
    g_test_preedit[n] = 0;
    g_test_preedit_caret = utf8_bytes_at(g_test_preedit, caret_chars);
    g_test_preedit_enabled = 1;
}

void naxui_test_ime_emit_preedit_changed(void) {
    if (g_gtk_im && g_signal_emit_by_name) {
        g_signal_emit_by_name(g_gtk_im, "preedit-changed");
    }
}

void naxui_test_ime_emit_commit(const char *text) {
    if (g_gtk_im && g_signal_emit_by_name) {
        g_signal_emit_by_name(g_gtk_im, "commit", text ? text : "");
    }
}

void naxui_test_ime_clear_preedit(void) {
    g_test_preedit_enabled = 0;
    g_test_preedit[0] = 0;
    g_test_preedit_caret = 0;
    if (g_gtk_im && g_signal_emit_by_name) {
        g_signal_emit_by_name(g_gtk_im, "preedit-changed");
    }
}
#endif

// ---------------------------------------------------------------------------
// Clipboard: own the CLIPBOARD selection and serve/request UTF-8 text.
// ---------------------------------------------------------------------------

static void selection_request(XSelectionRequestEvent *req) {
    XSelectionEvent ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = SelectionNotify;
    ev.display = req->display;
    ev.requestor = req->requestor;
    ev.selection = req->selection;
    ev.target = req->target;
    ev.time = req->time;
    ev.property = None;
    if (req->property == None) req->property = req->target;
    if (req->selection == a_clipboard && g_clipboard_set) {
        if (req->target == a_targets) {
            Atom list[2] = {a_utf8, XA_STRING};
            XChangeProperty(g_dpy, req->requestor, req->property, XA_ATOM, 32,
                            PropModeReplace, (unsigned char *) list, 2);
            ev.property = req->property;
        } else if (req->target == a_utf8 || req->target == XA_STRING) {
            Atom type = req->target == a_utf8 ? a_utf8 : XA_STRING;
            XChangeProperty(g_dpy, req->requestor, req->property, type, 8,
                            PropModeReplace, (unsigned char *) g_clipboard,
                            (int) strlen(g_clipboard));
            ev.property = req->property;
        }
    }
    XSendEvent(g_dpy, req->requestor, False, 0, (XEvent *) &ev);
    XFlush(g_dpy);
}

static void selection_notify(XSelectionEvent *sel) {
    if (sel->selection != a_clipboard) return;
    if (sel->property == None) {
        if (g_paste_target == a_utf8) {
            g_paste_target = XA_STRING;
            XConvertSelection(g_dpy, a_clipboard, XA_STRING, a_prop, g_win, CurrentTime);
            XFlush(g_dpy);
        }
        return;
    }
    Atom type = 0;
    int format = 0;
    unsigned long nitems = 0;
    unsigned long after = 0;
    unsigned char *data = NULL;
    if (XGetWindowProperty(g_dpy, g_win, sel->property, 0, TEXT_MAX / 4, False,
                           AnyPropertyType, &type, &format, &nitems, &after,
                           &data) != Success) {
        return;
    }
    if (data && nitems > 0) {
        int n = (int) nitems;
        if (n > (int) sizeof(g_event_text) - 1) n = (int) sizeof(g_event_text) - 1;
        memcpy(g_event_text, data, n);
        g_event_text[n] = 0;
        g_event = 6;
    }
    if (data) XFree(data);
    XDeleteProperty(g_dpy, g_win, sel->property);
    g_paste_target = 0;
}

static void copy_event_text(const char *text) {
    if (!text) {
        g_event_text[0] = 0;
        return;
    }
    int n = (int) strlen(text);
    if (n > (int) sizeof(g_event_text) - 1) n = (int) sizeof(g_event_text) - 1;
    memcpy(g_event_text, text, n);
    g_event_text[n] = 0;
}

void nu_set_clipboard(const char *text) {
    if (!text) return;
    int n = (int) strlen(text);
    if (n > TEXT_MAX - 1) n = TEXT_MAX - 1;
    memcpy(g_clipboard, text, n);
    g_clipboard[n] = 0;
    g_clipboard_set = 1;
    if (g_gtk_active && g_gtk_clipboard_atom && gtk_clipboard_get) {
        void *clipboard = gtk_clipboard_get(g_gtk_clipboard_atom);
        if (clipboard && gtk_clipboard_set_text) {
            gtk_clipboard_set_text(clipboard, g_clipboard, n);
        }
        return;
    }
    if (g_dpy && g_win) {
        XSetSelectionOwner(g_dpy, a_clipboard, g_win, CurrentTime);
        XFlush(g_dpy);
    }
}

void nu_request_paste(void) {
    if (g_gtk_active && g_gtk_clipboard_atom && gtk_clipboard_get) {
        void *clipboard = gtk_clipboard_get(g_gtk_clipboard_atom);
        if (clipboard && gtk_clipboard_request_text) {
            gtk_clipboard_request_text(
                clipboard, (void *) gtk_clipboard_text_cb,
                nax_window_signal_data(g_current_window));
        }
        return;
    }
    if (!g_dpy || !g_win) {
        if (g_clipboard_set) {
            copy_event_text(g_clipboard);
            g_pending_paste = 1;
        }
        return;
    }
    Window owner = XGetSelectionOwner(g_dpy, a_clipboard);
    if (owner == None) return;
    if (owner == g_win) {
        if (g_clipboard_set) {
            copy_event_text(g_clipboard);
            g_pending_paste = 1;
        }
        return;
    }
    g_paste_target = a_utf8;
    XConvertSelection(g_dpy, a_clipboard, a_utf8, a_prop, g_win, CurrentTime);
    XFlush(g_dpy);
}

int nu_open(int w, int h, const char *title) {
    setlocale(LC_CTYPE, "");
    g_linux_backend = NAXUI_LINUX_BACKEND_NONE;
    g_width = w;
    g_height = h;
    const char *requested = getenv("NAXUI_NATIVE");
    int want_gtk = 1;
    int force_gtk = 0;
    if (requested) {
        if (strcmp(requested, "gtk") == 0) {
            force_gtk = 1;
        } else if (strcmp(requested, "gl") == 0 ||
                   strcmp(requested, "x11") == 0 ||
                   strcmp(requested, "cairo") == 0) {
            want_gtk = 0;
        }
    }
    if (want_gtk) {
        if (gtk_open(w, h, title) && ng_open_external(w, h, 1)) {
            g_use_gtk = 1;
            g_use_gl = 1;
            g_linux_backend = NAXUI_LINUX_BACKEND_GTK3_GL;
            g_is_snapshot = 0;
            const char *display_name = NULL;
            if (gdk_display_get_default && gdk_display_get_name) {
                void *display = gdk_display_get_default();
                if (display) display_name = gdk_display_get_name(display);
            }
            fprintf(stderr, "native: GTK3 + GtkGLArea window backend (%s)\n",
                    display_name ? display_name : "unknown display");
            g_windows[g_current_window].open = 1;
            g_window_count += 1;
            snprintf(g_window_title, sizeof(g_window_title), "%s",
                     title ? title : "NaxUI");
            return 1;
        }
        if (g_gtk_active) {
            if (g_gtk_window && gtk_widget_destroy) gtk_widget_destroy(g_gtk_window);
            while (gtk_events_pending && gtk_events_pending()) {
                gtk_main_iteration_do(0);
            }
            if (g_gtk_im && g_object_unref) g_object_unref(g_gtk_im);
            g_gtk_window = NULL;
            g_gtk_area = NULL;
            g_gtk_im = NULL;
            g_gtk_active = 0;
            g_event = 0;
            ng_close();
        }
        if (g_current_window != 0) {
            fprintf(stderr,
                    "native: Linux GTK multi-window failed for window id %d; "
                    "additional windows require the GTK3 + GtkGLArea backend\n",
                    g_current_window);
            return 0;
        }
        if (force_gtk) {
            NAXUI_LOG_ERROR("gtk", "GTK3 was requested but the backend is unavailable");
            fprintf(stderr, "native: GTK3 backend unavailable\n");
            return 0;
        }
    }
    g_dpy = XOpenDisplay(NULL);
    if (!g_dpy) {
        NAXUI_LOG_ERROR("x11", "XOpenDisplay failed");
        return 0;
    }
    int screen = DefaultScreen(g_dpy);
    g_win = XCreateSimpleWindow(g_dpy, RootWindow(g_dpy, screen), 0, 0, w, h, 1,
                                BlackPixel(g_dpy, screen), WhitePixel(g_dpy, screen));
    XStoreName(g_dpy, g_win, title ? title : "NaxUI");
    Atom wm_delete = XInternAtom(g_dpy, "WM_DELETE_WINDOW", False);
    XSetWMProtocols(g_dpy, g_win, &wm_delete, 1);
    XSelectInput(g_dpy, g_win, ExposureMask | ButtonPressMask | ButtonReleaseMask |
                   StructureNotifyMask |
                   KeyPressMask | KeyReleaseMask | FocusChangeMask | PointerMotionMask |
                   EnterWindowMask | LeaveWindowMask);
    a_clipboard = XInternAtom(g_dpy, "CLIPBOARD", False);
    a_utf8 = XInternAtom(g_dpy, "UTF8_STRING", False);
    a_targets = XInternAtom(g_dpy, "TARGETS", False);
    a_prop = XInternAtom(g_dpy, "NAXUI_CLIPBOARD", False);
    XSetLocaleModifiers("");
    g_im = XOpenIM(g_dpy, NULL, NULL, NULL);
    if (g_im) {
        XIMCallback draw_cb;
        XIMCallback caret_cb;
        XIMCallback start_cb;
        XIMCallback done_cb;
        XIMCallback status_start;
        XIMCallback status_done;
        memset(&draw_cb, 0, sizeof(draw_cb));
        memset(&caret_cb, 0, sizeof(caret_cb));
        memset(&start_cb, 0, sizeof(start_cb));
        memset(&done_cb, 0, sizeof(done_cb));
        memset(&status_start, 0, sizeof(status_start));
        memset(&status_done, 0, sizeof(status_done));
        draw_cb.callback = (XIMProc) preedit_draw_cb;
        caret_cb.callback = (XIMProc) preedit_caret_cb;
        start_cb.callback = (XIMProc) preedit_start_cb;
        done_cb.callback = (XIMProc) preedit_done_cb;
        status_start.callback = (XIMProc) status_start_cb;
        status_done.callback = (XIMProc) status_done_cb;
        XVaNestedList preedit_attrs = XVaCreateNestedList(0,
            XNPreeditDrawCallback, &draw_cb,
            XNPreeditCaretCallback, &caret_cb,
            XNPreeditStartCallback, &start_cb,
            XNPreeditDoneCallback, &done_cb,
            XNSpotLocation, &g_spot,
            NULL);
        XVaNestedList status_attrs = XVaCreateNestedList(0,
            XNStatusStartCallback, &status_start,
            XNStatusDoneCallback, &status_done,
            NULL);
        if (preedit_attrs) {
            g_ic = XCreateIC(g_im,
                             XNInputStyle, XIMPreeditCallbacks | XIMStatusCallbacks,
                             XNClientWindow, g_win,
                             XNFocusWindow, g_win,
                             XNPreeditAttributes, preedit_attrs,
                             XNStatusAttributes, status_attrs,
                             (void *) 0);
            XFree(preedit_attrs);
        }
        if (status_attrs) XFree(status_attrs);
        if (!g_ic) {
            // Older/minimal XIM servers may reject callback preedit; keep input
            // usable with the server-side preedit window instead.
            g_ic = XCreateIC(g_im,
                             XNInputStyle, XIMPreeditNothing | XIMStatusNothing,
                             XNClientWindow, g_win,
                             XNFocusWindow, g_win,
                             (void *) 0);
        }
    }
    XMapWindow(g_dpy, g_win);
    XFlush(g_dpy);
    int want_gl = 1;
    if (requested && strcmp(requested, "cairo") == 0) want_gl = 0;
    if (want_gl) {
        g_use_gl = ng_open(g_dpy, (unsigned long) g_win, w, h);
    }
    if (g_use_gl) {
        g_linux_backend = NAXUI_LINUX_BACKEND_X11_EGL;
        fprintf(stderr, "native: EGL/GLES2 window backend\n");
        g_is_snapshot = 0;
        g_windows[g_current_window].open = 1;
        g_window_count += 1;
        snprintf(g_window_title, sizeof(g_window_title), "%s",
                 title ? title : "NaxUI");
        return 1;
    }
    g_surface = cairo_xlib_surface_create(g_dpy, g_win, DefaultVisual(g_dpy, screen), w, h);
    g_cr = cairo_create(g_surface);
    g_linux_backend = NAXUI_LINUX_BACKEND_X11_CAIRO;
    fprintf(stderr, "native: Cairo window backend\n");
    g_is_snapshot = 0;
    g_windows[g_current_window].open = 1;
    g_window_count += 1;
    snprintf(g_window_title, sizeof(g_window_title), "%s",
             title ? title : "NaxUI");
    return 1;
}

int nu_window_open(int id, int width, int height, const char *title) {
    if (id < 0 || id >= NU_MAX_WINDOWS) {
        NAXUI_LOG_ERROR("window", "window id %d is outside [0,%d]", id,
                        NU_MAX_WINDOWS - 1);
        fprintf(stderr,
                "native: Linux window id %d is outside the supported [0,15] range\n",
                id);
        return 0;
    }
    nax_select_slot(id);
    if (g_windows[id].open) return 1;
    g_windows[id].mode = NU_WINDOW_MODE_RESTORED;
    g_windows[id].borderless = 0;
    if (id != 0 && !g_use_gtk) {
        NAXUI_LOG_ERROR("window",
                        "window id %d requires GTK3 multi-window support", id);
        fprintf(stderr,
                "native: Linux window id %d requires the GTK3 + GtkGLArea backend; "
                "the X11/EGL and Cairo fallbacks remain single-window\n",
                id);
        return 0;
    }
    int opened = nu_open(width, height, title);
    if (opened && id > 0) {
        fprintf(stderr,
                "native: Linux GTK multi-window enabled for window id %d\n",
                id);
    }
    return opened;
}

int nu_window_close(int id) {
    if (id < 0 || id >= NU_MAX_WINDOWS || !g_windows[id].open) return 0;
    if (g_use_gtk) {
        if (!nax_select_slot(id)) return 0;
        if (g_gtk_area && gtk_gl_area_make_current) {
            gtk_gl_area_make_current(g_gtk_area);
        }
        ng_select_window(id);
        ng_close();
        if (g_gtk_im && gtk_im_context_set_client_window) {
            gtk_im_context_set_client_window(g_gtk_im, NULL);
        }
        if (g_gtk_im && g_object_unref) g_object_unref(g_gtk_im);
        g_gtk_im = NULL;
        g_closing_window = id;
        if (g_gtk_window && gtk_widget_destroy) {
            gtk_widget_destroy(g_gtk_window);
        }
        g_closing_window = -1;
        while (gtk_events_pending && gtk_main_iteration_do &&
               gtk_events_pending()) {
            gtk_main_iteration_do(0);
        }
        g_windows[id].gtk_window = NULL;
        g_windows[id].gtk_area = NULL;
        g_windows[id].gtk_im = NULL;
        g_windows[id].gtk_active = 0;
        g_windows[id].open = 0;
        g_windows[id].destroy_requested = 0;
        g_windows[id].title[0] = 0;
        g_windows[id].mode = NU_WINDOW_MODE_RESTORED;
        g_windows[id].borderless = 0;
        if (g_window_count > 0) g_window_count -= 1;
        if (g_event_window == id) {
            g_event_window = -1;
            g_event = 0;
        }
        return 1;
    }
    if (id != 0) return 0;
    nu_close();
    return 1;
}

int nu_window_focus(int id) {
    if (id < 0 || id >= NU_MAX_WINDOWS || !g_windows[id].open) return 0;
    if (!nax_select_slot(id)) return 0;
    if (g_gtk_active && g_gtk_window && gtk_window_present) {
        gtk_window_present(g_gtk_window);
        return 1;
    }
    if (g_dpy && g_win) {
        XRaiseWindow(g_dpy, g_win);
        XSetInputFocus(g_dpy, g_win, RevertToParent, CurrentTime);
        XFlush(g_dpy);
        return 1;
    }
    return 0;
}

int nu_window_count(void) { return g_window_count; }
int nu_window_exists(int id) {
    return id >= 0 && id < NU_MAX_WINDOWS && g_windows[id].open ? 1 : 0;
}
int nu_select_window(int id) {
    if (!nu_window_exists(id)) return 0;
    if (!nax_select_slot(id)) return 0;
    ng_select_window(id);
    return 1;
}
const char *nu_window_title(int id) {
    return nu_window_exists(id) ? g_windows[id].title : "";
}
int nu_window_width(int id) {
    if (!nu_window_exists(id) || !nax_select_slot(id)) return 0;
    if (g_use_gtk && g_gtk_window && gtk_widget_get_allocated_width) {
        int width = gtk_widget_get_allocated_width(g_gtk_window);
        if (width > 0) {
            g_windows[id].width = width;
            return width;
        }
    }
    if (id == 0 && g_dpy && g_win) {
        XWindowAttributes attrs;
        if (XGetWindowAttributes(g_dpy, g_win, &attrs) && attrs.width > 0) {
            g_windows[id].width = attrs.width;
            return attrs.width;
        }
    }
    return g_windows[id].width;
}
int nu_window_height(int id) {
    if (!nu_window_exists(id) || !nax_select_slot(id)) return 0;
    if (g_use_gtk && g_gtk_window && gtk_widget_get_allocated_height) {
        int height = gtk_widget_get_allocated_height(g_gtk_window);
        if (height > 0) {
            g_windows[id].height = height;
            return height;
        }
    }
    if (id == 0 && g_dpy && g_win) {
        XWindowAttributes attrs;
        if (XGetWindowAttributes(g_dpy, g_win, &attrs) && attrs.height > 0) {
            g_windows[id].height = attrs.height;
            return attrs.height;
        }
    }
    return g_windows[id].height;
}

static void nax_x11_wm_state(Window win, int add, const char *name_a,
                             const char *name_b) {
    if (!g_dpy || !win || !name_a) return;
    Atom state_atom = XInternAtom(g_dpy, "_NET_WM_STATE", False);
    Atom a = XInternAtom(g_dpy, name_a, False);
    Atom b = (name_b && name_b[0]) ? XInternAtom(g_dpy, name_b, False) : 0;
    XEvent event;
    memset(&event, 0, sizeof(event));
    event.xclient.type = ClientMessage;
    event.xclient.window = win;
    event.xclient.message_type = state_atom;
    event.xclient.format = 32;
    event.xclient.data.l[0] = add ? 1 : 0;
    event.xclient.data.l[1] = (long) a;
    event.xclient.data.l[2] = (long) b;
    event.xclient.data.l[3] = 1;
    XSendEvent(g_dpy, RootWindow(g_dpy, DefaultScreen(g_dpy)), False,
               SubstructureRedirectMask | SubstructureNotifyMask, &event);
    XFlush(g_dpy);
}

static long nax_now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (long) ts.tv_sec * 1000L + ts.tv_nsec / 1000000L;
}

static void nax_sleep_ms(int ms) {
    struct timespec ts;
    ts.tv_sec = ms / 1000;
    ts.tv_nsec = (long) (ms % 1000) * 1000000L;
    nanosleep(&ts, NULL);
}

static void nax_pump_gtk_events(void) {
    if (!gtk_events_pending || !gtk_main_iteration_do) return;
    while (gtk_events_pending()) {
        gtk_main_iteration_do(0);
    }
}

// GTK3 GdkWindowState bits. Declared locally because the shim deliberately
// avoids a compile-time GTK dependency.
#define NAXUI_GDK_WINDOW_STATE_ICONIFIED (1 << 1)
#define NAXUI_GDK_WINDOW_STATE_MAXIMIZED (1 << 2)
#define NAXUI_GDK_WINDOW_STATE_FULLSCREEN (1 << 4)

static int nax_gtk_window_mode(void) {
    if (!g_gtk_window || !gtk_widget_get_window) return -1;
    void *gdk_window = gtk_widget_get_window(g_gtk_window);
    if (gdk_window && gdk_window_get_state) {
        int state = gdk_window_get_state(gdk_window);
        if (state & NAXUI_GDK_WINDOW_STATE_ICONIFIED) {
            return NU_WINDOW_MODE_MINIMIZED;
        }
        if (state & NAXUI_GDK_WINDOW_STATE_FULLSCREEN) {
            return NU_WINDOW_MODE_FULLSCREEN;
        }
        if (state & NAXUI_GDK_WINDOW_STATE_MAXIMIZED) {
            return NU_WINDOW_MODE_MAXIMIZED;
        }
    }
    if (gtk_window_is_maximized && gtk_window_is_maximized(g_gtk_window)) {
        return NU_WINDOW_MODE_MAXIMIZED;
    }
    return NU_WINDOW_MODE_RESTORED;
}

static int nax_x11_has_wm(void) {
    if (!g_dpy) return 0;
    Atom check = XInternAtom(g_dpy, "_NET_SUPPORTING_WM_CHECK", False);
    if (check == None) return 0;
    Atom actual_type = None;
    int actual_format = 0;
    unsigned long nitems = 0;
    unsigned long bytes_after = 0;
    unsigned char *data = NULL;
    if (XGetWindowProperty(g_dpy, DefaultRootWindow(g_dpy), check, 0, 1, False,
                           XA_WINDOW, &actual_type, &actual_format, &nitems,
                           &bytes_after, &data) != Success) {
        return 0;
    }
    int present = data && actual_type != None && nitems > 0 ? 1 : 0;
    if (data) XFree(data);
    return present;
}

static int nax_x11_window_mode(Window win) {
    if (!g_dpy || !win) return -1;
    Atom state_atom = XInternAtom(g_dpy, "_NET_WM_STATE", False);
    if (state_atom == None) return -1;
    Atom actual_type = None;
    int actual_format = 0;
    unsigned long nitems = 0;
    unsigned long bytes_after = 0;
    unsigned char *data = NULL;
    if (XGetWindowProperty(g_dpy, win, state_atom, 0, 1024, False, XA_ATOM,
                           &actual_type, &actual_format, &nitems, &bytes_after,
                           &data) != Success) {
        return -1;
    }
    if (!data || actual_type == None || actual_format != 32) {
        if (data) XFree(data);
        return NU_WINDOW_MODE_RESTORED;
    }
    Atom fullscreen = XInternAtom(g_dpy, "_NET_WM_STATE_FULLSCREEN", False);
    Atom hidden = XInternAtom(g_dpy, "_NET_WM_STATE_HIDDEN", False);
    Atom max_vert = XInternAtom(g_dpy, "_NET_WM_STATE_MAXIMIZED_VERT", False);
    Atom max_horz = XInternAtom(g_dpy, "_NET_WM_STATE_MAXIMIZED_HORZ", False);
    int mode = NU_WINDOW_MODE_RESTORED;
    long *atoms = (long *) data;
    for (unsigned long i = 0; i < nitems; ++i) {
        Atom atom = (Atom) atoms[i];
        if (atom == hidden) {
            mode = NU_WINDOW_MODE_MINIMIZED;
        } else if (atom == fullscreen) {
            if (mode != NU_WINDOW_MODE_MINIMIZED) {
                mode = NU_WINDOW_MODE_FULLSCREEN;
            }
        } else if ((atom == max_vert || atom == max_horz) &&
                   mode == NU_WINDOW_MODE_RESTORED) {
            mode = NU_WINDOW_MODE_MAXIMIZED;
        }
    }
    XFree(data);
    return mode;
}

static int nax_wait_window_mode(int expected, int timeout_ms) {
    long deadline = nax_now_ms() + timeout_ms;
    for (;;) {
        int actual = g_use_gtk ? nax_gtk_window_mode()
                               : nax_x11_window_mode(g_win);
        if (actual == expected) return 1;
        if (nax_now_ms() >= deadline) return 0;
        if (g_use_gtk) nax_pump_gtk_events();
        nax_sleep_ms(5);
    }
}

static int nax_wait_position(int id, int x, int y, int tolerance,
                             int timeout_ms) {
    long deadline = nax_now_ms() + timeout_ms;
    for (;;) {
        if (nu_window_position_known(id)) {
            int actual_x = nu_window_position_x(id);
            int actual_y = nu_window_position_y(id);
            if (abs(actual_x - x) <= tolerance &&
                    abs(actual_y - y) <= tolerance) {
                return 1;
            }
        }
        if (nax_now_ms() >= deadline) return 0;
        if (g_use_gtk) nax_pump_gtk_events();
        nax_sleep_ms(5);
    }
}

int nu_window_set_mode(int id, int mode) {
    if (mode < NU_WINDOW_MODE_RESTORED || mode > NU_WINDOW_MODE_FULLSCREEN) {
        return 0;
    }
    if (!nu_window_exists(id) || !nax_select_slot(id)) return 0;
    if (mode != NU_WINDOW_MODE_RESTORED && nu_window_borderless(id) == 1) {
        NAXUI_LOG_WARN("window", "cannot change mode while borderless is enabled");
        return 0;
    }
    if (g_use_gtk) {
        if (!g_gtk_window || !gtk_window_maximize || !gtk_window_unmaximize ||
            !gtk_window_iconify || !gtk_window_deiconify ||
            !gtk_window_fullscreen || !gtk_window_unfullscreen) {
            return 0;
        }
        if (mode == NU_WINDOW_MODE_RESTORED) {
            gtk_window_deiconify(g_gtk_window);
            gtk_window_unmaximize(g_gtk_window);
            gtk_window_unfullscreen(g_gtk_window);
            gtk_window_present(g_gtk_window);
        } else if (mode == NU_WINDOW_MODE_MAXIMIZED) {
            gtk_window_deiconify(g_gtk_window);
            gtk_window_unfullscreen(g_gtk_window);
            gtk_window_maximize(g_gtk_window);
        } else if (mode == NU_WINDOW_MODE_MINIMIZED) {
            gtk_window_iconify(g_gtk_window);
        } else {
            gtk_window_deiconify(g_gtk_window);
            gtk_window_unmaximize(g_gtk_window);
            gtk_window_fullscreen(g_gtk_window);
        }
        if (!nax_wait_window_mode(mode, 750)) {
            int actual = nax_gtk_window_mode();
            NAXUI_LOG_WARN("window",
                           "GTK3 did not reach requested mode %d (actual=%d)",
                           mode, actual);
            if (actual >= 0) g_windows[id].mode = actual;
            return 0;
        }
        g_windows[id].mode = mode;
        return 1;
    }
    if (id != 0 || !g_dpy || !g_win) return 0;
    if (mode != NU_WINDOW_MODE_RESTORED && !nax_x11_has_wm()) {
        NAXUI_LOG_WARN("window",
                       "window-manager state changes need an EWMH window manager");
        return 0;
    }
    if (mode == NU_WINDOW_MODE_RESTORED) {
        XMapWindow(g_dpy, g_win);
        nax_x11_wm_state(g_win, 0, "_NET_WM_STATE_MAXIMIZED_VERT",
                         "_NET_WM_STATE_MAXIMIZED_HORZ");
        nax_x11_wm_state(g_win, 0, "_NET_WM_STATE_FULLSCREEN", NULL);
        XFlush(g_dpy);
    } else if (mode == NU_WINDOW_MODE_MAXIMIZED) {
        XMapWindow(g_dpy, g_win);
        nax_x11_wm_state(g_win, 0, "_NET_WM_STATE_FULLSCREEN", NULL);
        nax_x11_wm_state(g_win, 1, "_NET_WM_STATE_MAXIMIZED_VERT",
                         "_NET_WM_STATE_MAXIMIZED_HORZ");
    } else if (mode == NU_WINDOW_MODE_MINIMIZED) {
        XIconifyWindow(g_dpy, g_win, DefaultScreen(g_dpy));
        XFlush(g_dpy);
    } else {
        XMapWindow(g_dpy, g_win);
        nax_x11_wm_state(g_win, 0, "_NET_WM_STATE_MAXIMIZED_VERT",
                         "_NET_WM_STATE_MAXIMIZED_HORZ");
        nax_x11_wm_state(g_win, 1, "_NET_WM_STATE_FULLSCREEN", NULL);
    }
    if (!nax_wait_window_mode(mode, 750)) {
        int actual = nax_x11_window_mode(g_win);
        NAXUI_LOG_WARN("window",
                       "X11 did not reach requested mode %d (actual=%d)",
                       mode, actual);
        if (actual >= 0) g_windows[id].mode = actual;
        return 0;
    }
    g_windows[id].mode = mode;
    return 1;
}

int nu_window_mode(int id) {
    if (!nu_window_exists(id) || !nax_select_slot(id)) return -1;
    if (g_use_gtk) {
        int actual = nax_gtk_window_mode();
        if (actual >= 0) {
            g_windows[id].mode = actual;
            return actual;
        }
    } else if (id == 0 && g_dpy && g_win && nax_x11_has_wm()) {
        int actual = nax_x11_window_mode(g_win);
        if (actual >= 0) {
            g_windows[id].mode = actual;
            return actual;
        }
    }
    return g_windows[id].mode;
}

int nu_window_set_position(int id, int x, int y) {
    if (!nu_window_exists(id) || !nax_select_slot(id)) return 0;
    int current_mode = nu_window_mode(id);
    if (current_mode == NU_WINDOW_MODE_FULLSCREEN ||
            current_mode == NU_WINDOW_MODE_MINIMIZED) {
        NAXUI_LOG_WARN("window", "cannot move a fullscreen or minimized window");
        return 0;
    }
    if (g_use_gtk) {
        if (!g_gtk_window || !gtk_window_move) return 0;
        gtk_window_move(g_gtk_window, x, y);
        if (!nax_wait_position(id, x, y, 2, 750)) {
            NAXUI_LOG_WARN("window",
                           "GTK3 did not move to %d,%d (actual=%d,%d)",
                           x, y, nu_window_position_x(id),
                           nu_window_position_y(id));
            return 0;
        }
        return 1;
    }
    if (id != 0 || !g_dpy || !g_win) return 0;
    XMoveWindow(g_dpy, g_win, x, y);
    XFlush(g_dpy);
    if (!nax_wait_position(id, x, y, 2, 750)) {
        NAXUI_LOG_WARN("window",
                       "X11 did not move to %d,%d (actual=%d,%d)",
                       x, y, nu_window_position_x(id),
                       nu_window_position_y(id));
        return 0;
    }
    return 1;
}

// Return the window's origin in root/global coordinates. gtk_window_get_position
// reports GTK's last requested position and can lag behind or disagree with the
// window manager after maximize/restore; GdkWindow origin is the live value.
// Subtract _NET_FRAME_EXTENTS so x/y round-trips with gtk_window_move, which
// positions the window-manager frame rather than the client area.
static int nax_x11_frame_offsets(Display *dpy, Window win, int *left, int *top) {
    if (!dpy || !win) return 0;
    Atom atom = XInternAtom(dpy, "_NET_FRAME_EXTENTS", False);
    if (atom == None) return 0;
    Atom actual_type = None;
    int actual_format = 0;
    unsigned long nitems = 0;
    unsigned long bytes_after = 0;
    unsigned char *data = NULL;
    if (XGetWindowProperty(dpy, win, atom, 0, 4, False, XA_CARDINAL,
                           &actual_type, &actual_format, &nitems,
                           &bytes_after, &data) != Success) {
        return 0;
    }
    if (!data || actual_type == None || actual_format != 32 || nitems < 4) {
        if (data) XFree(data);
        return 0;
    }
    long *extents = (long *) data;
    *left = (int) extents[0];
    *top = (int) extents[2];
    XFree(data);
    return 1;
}

static int nax_x11_window_root_position(Display *dpy, Window win, int *x, int *y) {
    if (!dpy || !win) return 0;
    Window child = 0;
    int root_x = 0;
    int root_y = 0;
    if (!XTranslateCoordinates(dpy, win, DefaultRootWindow(dpy),
                               0, 0, &root_x, &root_y, &child)) {
        return 0;
    }
    int left = 0;
    int top = 0;
    nax_x11_frame_offsets(dpy, win, &left, &top);
    *x = root_x - left;
    *y = root_y - top;
    return 1;
}

static int nax_gtk_x11_window_root_position(int *x, int *y) {
    if (!g_gtk_window || !gtk_widget_get_window || !gdk_display_get_default ||
        !g_type_check_instance_is_a || !gdk_x11_display_get_type ||
        !gdk_x11_display_get_xdisplay || !gdk_x11_window_get_xid) {
        return 0;
    }
    void *display = gdk_display_get_default();
    if (!display || !g_type_check_instance_is_a(display, gdk_x11_display_get_type())) {
        return 0;
    }
    void *gdk_window = gtk_widget_get_window(g_gtk_window);
    if (!gdk_window) return 0;
    Display *dpy = (Display *) gdk_x11_display_get_xdisplay(display);
    Window xid = (Window) gdk_x11_window_get_xid(gdk_window);
    return nax_x11_window_root_position(dpy, xid, x, y);
}

static int nax_window_root_position(int *x, int *y) {
    if (g_use_gtk) {
        if (nax_gtk_x11_window_root_position(x, y)) return 1;
        if (!g_gtk_window || !gdk_window_get_origin || !gtk_widget_get_window) {
            return 0;
        }
        void *gdk_window = gtk_widget_get_window(g_gtk_window);
        if (!gdk_window) return 0;
        return gdk_window_get_origin(gdk_window, x, y) ? 1 : 0;
    }
    return nax_x11_window_root_position(g_dpy, g_win, x, y);
}

int nu_window_position_known(int id) {
    int x = 0;
    int y = 0;
    if (!nu_window_exists(id) || !nax_select_slot(id)) return 0;
    if (nax_window_root_position(&x, &y)) return 1;
    if (g_use_gtk) {
        if (!g_gtk_window || !gtk_window_get_position) return 0;
        gtk_window_get_position(g_gtk_window, &x, &y);
        return 1;
    }
    return 0;
}

int nu_window_position_x(int id) {
    int x = 0;
    int y = 0;
    if (!nu_window_exists(id) || !nax_select_slot(id)) return 0;
    if (nax_window_root_position(&x, &y)) return x;
    if (g_use_gtk) {
        if (!g_gtk_window || !gtk_window_get_position) return 0;
        gtk_window_get_position(g_gtk_window, &x, &y);
        return x;
    }
    return 0;
}

int nu_window_position_y(int id) {
    int x = 0;
    int y = 0;
    if (!nu_window_exists(id) || !nax_select_slot(id)) return 0;
    if (nax_window_root_position(&x, &y)) return y;
    if (g_use_gtk) {
        if (!g_gtk_window || !gtk_window_get_position) return 0;
        gtk_window_get_position(g_gtk_window, &x, &y);
        return y;
    }
    return 0;
}

int nu_window_set_borderless(int id, int borderless) {
    if (!nu_window_exists(id) || !nax_select_slot(id)) return 0;
    if (nu_window_mode(id) == NU_WINDOW_MODE_FULLSCREEN) {
        NAXUI_LOG_WARN("window", "cannot change borderless while fullscreen");
        return 0;
    }
    int requested = borderless ? 1 : 0;
    if (g_use_gtk) {
        if (!g_gtk_window || !gtk_window_set_decorated) return 0;
        gtk_window_set_decorated(g_gtk_window, requested ? 0 : 1);
        nax_pump_gtk_events();
        int actual = nu_window_borderless(id);
        if (actual < 0 || actual != requested) {
            NAXUI_LOG_WARN("window",
                           "GTK3 borderless request %d did not apply (actual=%d)",
                           requested, actual);
            return 0;
        }
        g_windows[id].borderless = actual;
        return 1;
    }
    if (id != 0 || !g_dpy || !g_win) return 0;
    XSetWindowAttributes attrs;
    memset(&attrs, 0, sizeof(attrs));
    attrs.override_redirect = requested ? True : False;
    XChangeWindowAttributes(g_dpy, g_win, CWOverrideRedirect, &attrs);
    XFlush(g_dpy);
    int actual = nu_window_borderless(id);
    if (actual < 0 || actual != requested) {
        NAXUI_LOG_WARN("window",
                       "X11 borderless request %d did not apply (actual=%d)",
                       requested, actual);
        return 0;
    }
    g_windows[id].borderless = actual;
    return 1;
}

int nu_window_borderless(int id) {
    if (!nu_window_exists(id) || !nax_select_slot(id)) return -1;
    if (g_use_gtk) {
        if (!g_gtk_window || !gtk_window_get_decorated) return -1;
        return gtk_window_get_decorated(g_gtk_window) ? 0 : 1;
    }
    if (id != 0 || !g_dpy || !g_win) return -1;
    XWindowAttributes attrs;
    if (!XGetWindowAttributes(g_dpy, g_win, &attrs)) return -1;
    return attrs.override_redirect ? 1 : 0;
}

typedef struct {
    int x;
    int y;
    int width;
    int height;
    int work_x;
    int work_y;
    int work_width;
    int work_height;
    int scale_milli;
    int primary;
} nax_monitor_snapshot_t;

static int nax_gtk_monitor_api_ready(void) {
    return g_gtk_initialized && gdk_display_get_default &&
           gdk_display_get_n_monitors && gdk_display_get_monitor &&
           gdk_monitor_get_geometry;
}

static int nax_gtk_monitor_count(void) {
    void *display;
    int count;
    if (!nax_gtk_monitor_api_ready()) return 0;
    display = gdk_display_get_default();
    if (!display) return 0;
    count = gdk_display_get_n_monitors(display);
    if (count < 0) return 0;
    if (count > NU_MONITOR_MAX) count = NU_MONITOR_MAX;
    return count;
}

static int nax_gtk_monitor_snapshot(int index, nax_monitor_snapshot_t *out) {
    void *display;
    void *monitor;
    GdkRectangle geometry;
    GdkRectangle workarea;
    if (!out || index < 0 || !nax_gtk_monitor_api_ready()) return 0;
    display = gdk_display_get_default();
    if (!display || index >= gdk_display_get_n_monitors(display)) return 0;
    monitor = gdk_display_get_monitor(display, index);
    if (!monitor) return 0;
    memset(&geometry, 0, sizeof(geometry));
    gdk_monitor_get_geometry(monitor, &geometry);
    memset(&workarea, 0, sizeof(workarea));
    if (gdk_monitor_get_workarea) {
        gdk_monitor_get_workarea(monitor, &workarea);
    }
    if (workarea.width <= 0 || workarea.height <= 0) {
        workarea.x = geometry.x;
        workarea.y = geometry.y;
        workarea.width = geometry.width;
        workarea.height = geometry.height;
    }
    out->x = geometry.x;
    out->y = geometry.y;
    out->width = geometry.width;
    out->height = geometry.height;
    out->work_x = workarea.x;
    out->work_y = workarea.y;
    out->work_width = workarea.width;
    out->work_height = workarea.height;
    out->scale_milli = gdk_monitor_get_scale_factor
        ? gdk_monitor_get_scale_factor(monitor) * 1000
        : 1000;
    if (out->scale_milli <= 0) out->scale_milli = 1000;
    out->primary = gdk_monitor_is_primary
        ? (gdk_monitor_is_primary(monitor) ? 1 : 0)
        : (index == 0 ? 1 : 0);
    return 1;
}

static void nax_xrandr_load(void) {
    if (g_xrandr_checked) return;
    g_xrandr_checked = 1;
    g_xrandr_lib = dlopen("libXrandr.so.2", RTLD_NOW | RTLD_LOCAL);
    if (!g_xrandr_lib) return;
    xrr_get_monitors = (PFN_XRRGetMonitors) dlsym(g_xrandr_lib,
                                                  "XRRGetMonitors");
    xrr_free_monitors = (PFN_XRRFreeMonitors) dlsym(g_xrandr_lib,
                                                    "XRRFreeMonitors");
    if (!xrr_get_monitors || !xrr_free_monitors) {
        xrr_get_monitors = NULL;
        xrr_free_monitors = NULL;
    }
}

static int nax_x11_monitor_snapshot(int index, nax_monitor_snapshot_t *out) {
    Display *display;
    int owned = 0;
    int count = 0;
    nax_xrr_monitor_info_t *monitors = NULL;
    if (!out || index < 0) return 0;
    display = g_dpy;
    if (!display) {
        display = XOpenDisplay(NULL);
        if (!display) return 0;
        owned = 1;
    }
    nax_xrandr_load();
    if (xrr_get_monitors) {
        monitors = xrr_get_monitors(display, DefaultRootWindow(display), True,
                                    &count);
    }
    if (monitors && count > 0) {
        nax_xrr_monitor_info_t *monitor;
        if (index >= count) {
            xrr_free_monitors(monitors);
            if (owned) XCloseDisplay(display);
            return 0;
        }
        monitor = &monitors[index];
        out->x = monitor->x;
        out->y = monitor->y;
        out->width = monitor->width;
        out->height = monitor->height;
        // XRandR does not expose per-monitor work areas. Keep the monitor
        // rectangle explicit rather than fabricating dock/taskbar insets.
        out->work_x = monitor->x;
        out->work_y = monitor->y;
        out->work_width = monitor->width;
        out->work_height = monitor->height;
        out->scale_milli = 1000;
        out->primary = monitor->primary ? 1 : 0;
        xrr_free_monitors(monitors);
        if (owned) XCloseDisplay(display);
        return 1;
    }
    if (monitors) xrr_free_monitors(monitors);
    if (index != 0) {
        if (owned) XCloseDisplay(display);
        return 0;
    }
    out->x = 0;
    out->y = 0;
    out->width = DisplayWidth(display, DefaultScreen(display));
    out->height = DisplayHeight(display, DefaultScreen(display));
    out->work_x = 0;
    out->work_y = 0;
    out->work_width = out->width;
    out->work_height = out->height;
    out->scale_milli = 1000;
    out->primary = 1;
    if (owned) XCloseDisplay(display);
    return 1;
}

static int nax_monitor_count(void) {
    int count = nax_gtk_monitor_count();
    if (count > 0) return count;
    {
        nax_monitor_snapshot_t info;
        if (nax_x11_monitor_snapshot(0, &info)) return 1;
    }
    return 0;
}

static int nax_monitor_snapshot(int index, nax_monitor_snapshot_t *out) {
    if (nax_gtk_monitor_api_ready()) return nax_gtk_monitor_snapshot(index, out);
    return nax_x11_monitor_snapshot(index, out);
}

int nu_monitor_count(void) { return nax_monitor_count(); }

int nu_monitor_primary(void) {
    int count = nax_monitor_count();
    int index;
    for (index = 0; index < count; index++) {
        nax_monitor_snapshot_t info;
        if (nax_monitor_snapshot(index, &info) && info.primary) return index;
    }
    return count > 0 ? 0 : -1;
}

static int nax_monitor_getter(int index, int field) {
    nax_monitor_snapshot_t info;
    if (!nax_monitor_snapshot(index, &info)) return 0;
    switch (field) {
        case 0: return info.x;
        case 1: return info.y;
        case 2: return info.width;
        case 3: return info.height;
        case 4: return info.work_x;
        case 5: return info.work_y;
        case 6: return info.work_width;
        case 7: return info.work_height;
        case 8: return info.scale_milli;
        default: return 0;
    }
}

int nu_monitor_x(int index) { return nax_monitor_getter(index, 0); }
int nu_monitor_y(int index) { return nax_monitor_getter(index, 1); }
int nu_monitor_width(int index) { return nax_monitor_getter(index, 2); }
int nu_monitor_height(int index) { return nax_monitor_getter(index, 3); }
int nu_monitor_work_x(int index) { return nax_monitor_getter(index, 4); }
int nu_monitor_work_y(int index) { return nax_monitor_getter(index, 5); }
int nu_monitor_work_width(int index) { return nax_monitor_getter(index, 6); }
int nu_monitor_work_height(int index) { return nax_monitor_getter(index, 7); }
int nu_monitor_scale_milli(int index) { return nax_monitor_getter(index, 8); }

static int nax_gtk_window_monitor(void) {
    void *display;
    void *window;
    void *monitor;
    int count;
    int index;
    if (!nax_gtk_monitor_api_ready() || !gdk_display_get_monitor_at_window ||
        !g_gtk_area || !gtk_widget_get_window) {
        return -1;
    }
    display = gdk_display_get_default();
    window = gtk_widget_get_window(g_gtk_area);
    if (!display || !window) return -1;
    monitor = gdk_display_get_monitor_at_window(display, window);
    if (!monitor) return -1;
    count = gdk_display_get_n_monitors(display);
    for (index = 0; index < count; index++) {
        if (gdk_display_get_monitor(display, index) == monitor) return index;
    }
    return -1;
}

int nu_window_monitor(int id) {
    int x = 0;
    int y = 0;
    int count;
    int index;
    if (!nu_window_exists(id) || !nax_select_slot(id)) return -1;
    if (g_use_gtk) {
        index = nax_gtk_window_monitor();
        if (index >= 0) return index;
    }
    if (!nax_window_root_position(&x, &y)) return nu_monitor_primary();
    count = nax_monitor_count();
    for (index = 0; index < count; index++) {
        nax_monitor_snapshot_t info;
        if (!nax_monitor_snapshot(index, &info)) continue;
        if (x >= info.x && x < info.x + info.width &&
            y >= info.y && y < info.y + info.height) {
            return index;
        }
    }
    return nu_monitor_primary();
}

int nu_window_scale_milli(int id) {
    int monitor = nu_window_monitor(id);
    if (monitor < 0) return 0;
    return nax_monitor_getter(monitor, 8);
}

int nu_event_window(void) {
    if (g_event_window >= 0 && g_event_window < NU_MAX_WINDOWS &&
        g_windows[g_event_window].open) {
        return g_event_window;
    }
    if (!g_use_gtk && g_window_count > 0) return 0;
    return -1;
}
void nu_quit(void) {
    if (g_window_count > 0) nu_close();
}

int nu_snapshot_begin(int w, int h) {
    g_width = w;
    g_height = h;
    g_is_snapshot = 1;
    g_cairo_transform_depth = 0;
    g_surface = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, w, h);
    if (!g_surface) return 0;
    g_cr = cairo_create(g_surface);
    return g_cr ? 1 : 0;
}

int nu_snapshot_end(const char *path) {
    if (!g_cr || !g_surface) return 0;
    cairo_surface_flush(g_surface);
    int status = cairo_surface_write_to_png(g_surface, path);
    cairo_destroy(g_cr);
    cairo_surface_destroy(g_surface);
    g_cr = NULL;
    g_surface = NULL;
    g_is_snapshot = 0;
    g_cairo_transform_depth = 0;
    if (!g_use_gl && g_dpy) {
        XCloseDisplay(g_dpy);
        g_dpy = NULL;
        g_win = 0;
    }
    return status;
}

void nu_clear(int w, int h, int rgb) {
    (void)w;
    (void)h;
    if (g_use_gl && !g_is_snapshot) {
        ng_clear(rgb);
        return;
    }
    if (!g_cr) return;
    set_rgb(rgb, 255);
    cairo_paint(g_cr);
}

void nu_rect(int x, int y, int w, int h, int rgb, int alpha, int radius) {
    if (g_use_gl && !g_is_snapshot) {
        ng_rect(x, y, w, h, rgb, alpha, radius);
        return;
    }
    if (!g_cr) return;
    set_rgb(rgb, alpha);
    rounded_path(x, y, w, h, radius);
    cairo_fill(g_cr);
}

void nu_stroke(int x, int y, int w, int h, int rgb, int alpha, int radius, int width) {
    if (g_use_gl && !g_is_snapshot) {
        ng_stroke(x, y, w, h, rgb, alpha, radius, width);
        return;
    }
    if (!g_cr) return;
    set_rgb(rgb, alpha);
    cairo_set_line_width(g_cr, width);
    rounded_path(x + width / 2.0, y + width / 2.0, w - width, h - width, radius);
    cairo_stroke(g_cr);
}

void nu_line(int x1, int y1, int x2, int y2, int rgb, int alpha, int width) {
    if (g_use_gl && !g_is_snapshot) {
        ng_line(x1, y1, x2, y2, rgb, alpha, width);
        return;
    }
    if (!g_cr) return;
    set_rgb(rgb, alpha);
    cairo_set_line_width(g_cr, width);
    cairo_set_line_cap(g_cr, CAIRO_LINE_CAP_ROUND);
    cairo_move_to(g_cr, x1, y1);
    cairo_line_to(g_cr, x2, y2);
    cairo_stroke(g_cr);
}

void nu_text(int x, int y, const char *text, int size, int bold, int rgb, int alpha) {
    if (g_use_gl && !g_is_snapshot) {
        ng_text(x, y, text, size, bold, rgb, alpha);
        return;
    }
    if (!g_cr || !text) return;
    ntx_draw_text(g_cr, text, x, y, size, bold, rgb, alpha);
}

int nu_text_styled(int x, int y, const char *text, int size, int bold,
                   int italic, int rgb, int alpha) {
    if (g_use_gl && !g_is_snapshot) {
        return ng_text_styled(x, y, text, size, bold, italic, rgb, alpha);
    }
    if (!g_cr || !text || alpha <= 0) return 0;
    ntx_draw_text_styled(g_cr, text, x, y, size, bold, italic, rgb, alpha);
    return 1;
}

void nu_flush_text(void) {
    if (g_use_gl && !g_is_snapshot) {
        ng_flush_text();
        return;
    }
    // The Cairo fallback draws text immediately, so there is nothing queued.
}

int nu_image(int x, int y, int w, int h, const char *path, int opacity) {
    if (g_use_gl && !g_is_snapshot) {
        return ng_image(x, y, w, h, path, opacity);
    }
    if (!g_cr || !path || w <= 0 || h <= 0 || opacity <= 0) {
        NAXUI_LOG_DEBUG("image", "invalid image draw request");
        return 0;
    }
    naxui_image_t decoded;
    if (!naxui_image_decode(path, &decoded)) {
        NAXUI_LOG_WARN("image", "could not decode image: %s", path);
        return 0;
    }
    size_t count = (size_t) decoded.width * (size_t) decoded.height;
    if (count == 0 || count > 268435456U) {
        NAXUI_LOG_WARN("image", "image dimensions exceed the draw budget: %s",
                       path);
        return 0;
    }
    unsigned char *pixels = (unsigned char *) malloc(count * 4U);
    if (!pixels) {
        NAXUI_LOG_ERROR("image", "out of memory while drawing image: %s", path);
        return 0;
    }
    for (size_t i = 0; i < count; ++i) {
        unsigned int a = decoded.rgba[i * 4 + 3];
        pixels[i * 4 + 0] =
            (unsigned char) ((unsigned int) decoded.rgba[i * 4 + 2] * a / 255U);
        pixels[i * 4 + 1] =
            (unsigned char) ((unsigned int) decoded.rgba[i * 4 + 1] * a / 255U);
        pixels[i * 4 + 2] =
            (unsigned char) ((unsigned int) decoded.rgba[i * 4 + 0] * a / 255U);
        pixels[i * 4 + 3] = (unsigned char) a;
    }
    cairo_surface_t *image = cairo_image_surface_create_for_data(
        pixels, CAIRO_FORMAT_ARGB32, decoded.width, decoded.height,
        decoded.width * 4);
    if (!image) {
        NAXUI_LOG_ERROR("image", "could not create Cairo image surface: %s",
                        path);
        free(pixels);
        return 0;
    }
    cairo_surface_mark_dirty(image);
    cairo_save(g_cr);
    cairo_rectangle(g_cr, x, y, w, h);
    cairo_clip(g_cr);
    cairo_translate(g_cr, x, y);
    cairo_scale(g_cr, (double) w / decoded.width, (double) h / decoded.height);
    cairo_set_source_surface(g_cr, image, 0, 0);
    cairo_paint_with_alpha(g_cr, opacity / 255.0);
    cairo_restore(g_cr);
    cairo_surface_destroy(image);
    free(pixels);
    return 1;
}

int nu_svg(int x, int y, int w, int h, const char *commands, int opacity) {
    (void) x;
    (void) y;
    (void) w;
    (void) h;
    (void) commands;
    (void) opacity;
    // The Linux GTK backend has no native SVG rasterizer in this release; the
    // core paints an explicit unsupported-SVG placeholder instead.
    return 0;
}

void nu_present(void) {
    if (g_use_gtk && !g_is_snapshot) {
        if (g_gtk_area && gtk_widget_queue_draw) gtk_widget_queue_draw(g_gtk_area);
        return;
    }
    if (g_use_gl && !g_is_snapshot) {
        ng_present();
        return;
    }
    if (!g_cr || !g_surface) return;
    cairo_surface_flush(g_surface);
    if (g_dpy) XFlush(g_dpy);
}

int nu_poll(void) {
    if (g_use_gtk) {
        if (g_event != 0) {
            int pending = g_event;
            g_event = 0;
            return pending;
        }
        if (nax_poll_hotkey_event()) return 11;
        g_event = 0;
        int guard = 0;
        while (gtk_events_pending && gtk_main_iteration_do &&
               gtk_events_pending() && guard < 64) {
            gtk_main_iteration_do(0);
            guard += 1;
            if (g_event != 0) {
                int pending = g_event;
                g_event = 0;
                return pending;
            }
        }
        return 0;
    }
    if (!g_dpy) return 0;
    if (nax_poll_hotkey_event()) return 11;
    g_event = 0;
    if (g_pending_paste) {
        g_pending_paste = 0;
        g_event = 6;
        return g_event;
    }
    while (XPending(g_dpy) > 0) {
        XEvent e;
        XNextEvent(g_dpy, &e);
        if (e.type == SelectionRequest) {
            selection_request(&e.xselectionrequest);
            continue;
        }
        if (e.type == SelectionNotify) {
            selection_notify(&e.xselection);
            if (g_event == 6) return g_event;
            continue;
        }
        if (e.type == ButtonPress) {
            if (e.xbutton.button == Button4 || e.xbutton.button == Button5) {
                g_event = 5;
                g_event_x = e.xbutton.x;
                g_event_y = e.xbutton.y;
                g_event_scroll = e.xbutton.button == Button4 ? 40 : -40;
                return g_event;
            }
            g_event = 1;
            g_event_x = e.xbutton.x;
            g_event_y = e.xbutton.y;
            g_event_shift = (e.xbutton.state & ShiftMask) ? 1 : 0;
            g_event_ctrl = (e.xbutton.state & ControlMask) ? 1 : 0;
            g_event_alt = (e.xbutton.state & Mod1Mask) ? 1 : 0;
            g_event_meta = (e.xbutton.state & Mod4Mask) ? 1 : 0;
            return g_event;
        }
        if (e.type == ButtonRelease && e.xbutton.button == Button1) {
            g_event = 12;
            g_event_x = e.xbutton.x;
            g_event_y = e.xbutton.y;
            g_event_shift = (e.xbutton.state & ShiftMask) ? 1 : 0;
            g_event_ctrl = (e.xbutton.state & ControlMask) ? 1 : 0;
            g_event_alt = (e.xbutton.state & Mod1Mask) ? 1 : 0;
            g_event_meta = (e.xbutton.state & Mod4Mask) ? 1 : 0;
            return g_event;
        }
        if (e.type == MotionNotify) {
            g_event = NU_EVENT_POINTER_MOVE;
            g_event_x = e.xmotion.x;
            g_event_y = e.xmotion.y;
            return g_event;
        }
        if (e.type == EnterNotify) {
            g_event = NU_EVENT_POINTER_MOVE;
            g_event_x = e.xcrossing.x;
            g_event_y = e.xcrossing.y;
            return g_event;
        }
        if (e.type == LeaveNotify) {
            g_event = NU_EVENT_POINTER_LEAVE;
            return g_event;
        }
        if (e.type == ClientMessage) {
            g_event = 2;
            return g_event;
        }
        if (e.type == FocusIn) {
            if (g_ic) XSetICFocus(g_ic);
            continue;
        }
        if (e.type == FocusOut) {
            if (g_ic) XUnsetICFocus(g_ic);
            g_preedit[0] = 0;
            g_preedit_len = 0;
            g_preedit_caret = 0;
            g_preedit_active = 0;
            g_event = NU_EVENT_POINTER_BLUR;
            return g_event;
        }
        if (e.type == KeyPress) {
            if (g_ic && XFilterEvent(&e, g_win)) {
                continue;
            }
            char buf[256] = {0};
            KeySym ks = 0;
            int text_len = 0;
            g_event_shift = (e.xkey.state & ShiftMask) ? 1 : 0;
            g_event_ctrl = (e.xkey.state & ControlMask) ? 1 : 0;
            g_event_alt = (e.xkey.state & Mod1Mask) ? 1 : 0;
            g_event_meta = (e.xkey.state & Mod4Mask) ? 1 : 0;
            if (g_ic) {
                Status status = 0;
                text_len = Xutf8LookupString(g_ic, &e.xkey, buf, sizeof(buf) - 1, &ks, &status);
                if (status == XBufferOverflow) {
                    text_len = sizeof(buf) - 1;
                }
            } else {
                text_len = XLookupString(&e.xkey, buf, sizeof(buf) - 1, &ks, NULL);
            }
            KeySym sym = XLookupKeysym(&e.xkey, 0);
            g_event = 3;
            g_event_key = nax_key_token(sym, g_event_ctrl);
            g_event_text[0] = 0;
            g_event_repeat = (g_last_key == (unsigned long) sym && g_last_key_down) ? 1 : 0;
            g_last_key = (unsigned long) sym;
            g_last_key_down = 1;
            if (g_event_key != 0) {
                return g_event;
            }
            if (text_len > 0 && (unsigned char) buf[0] >= 32) {
                if (text_len > (int) sizeof(g_event_text) - 1) {
                    text_len = (int) sizeof(g_event_text) - 1;
                }
                memcpy(g_event_text, buf, text_len);
                g_event_text[text_len] = 0;
                g_event = 4;
                return g_event;
            }
            if (text_len > 0) {
                g_event_key = (unsigned char) buf[0];
            }
            return g_event;
        }
        if (e.type == KeyRelease) {
            g_event_shift = (e.xkey.state & ShiftMask) ? 1 : 0;
            g_event_ctrl = (e.xkey.state & ControlMask) ? 1 : 0;
            g_event_alt = (e.xkey.state & Mod1Mask) ? 1 : 0;
            g_event_meta = (e.xkey.state & Mod4Mask) ? 1 : 0;
            g_event_key = nax_key_token(XLookupKeysym(&e.xkey, 0), g_event_ctrl);
            g_event_repeat = 0;
            g_last_key = 0;
            g_last_key_down = 0;
            if (g_event_key == 0) {
                continue;
            }
            g_event = NU_EVENT_KEY_UP;
            return g_event;
        }
        if (e.type == DestroyNotify) {
            g_event = 2;
            return g_event;
        }
    }
    return 0;
}

int nu_event_x(void) { return g_event_x; }
int nu_event_y(void) { return g_event_y; }
int nu_event_width(void) { return g_event_width; }
int nu_event_height(void) { return g_event_height; }
int nu_event_key(void) { return g_event_key; }
int nu_event_scroll(void) { return g_event_scroll; }
int nu_event_scroll_x(void) { return g_event_scroll_x; }
int nu_event_shift(void) { return g_event_shift; }
int nu_event_ctrl(void) { return g_event_ctrl; }
int nu_event_alt(void) { return g_event_alt; }
int nu_event_meta(void) { return g_event_meta; }
int nu_event_repeat(void) { return g_event_repeat; }
const char *nu_event_text(void) { return g_event_text; }

#ifdef NAXUI_GTK_A11Y
void nax_gtk_a11y_activate(int x, int y) {
    if (!g_gtk_active) return;
    g_event_x = x;
    g_event_y = y;
    g_event_shift = 0;
    g_event_ctrl = 0;
    g_event_alt = 0;
    g_event_meta = 0;
    g_event = 1;
}

void nax_gtk_a11y_set_selection(const char *path, int byte_anchor,
                                int byte_caret) {
    if (!g_gtk_active || !path) return;
    snprintf(g_event_text, sizeof(g_event_text), "%s", path);
    g_event_key = byte_anchor;
    g_event_scroll = byte_caret;
    g_event_window = g_current_window;
    g_event = 10;
}
#endif

void nu_resize(int w, int h) {
    if (w < 1 || h < 1) return;
    g_width = w;
    g_height = h;
    if (g_use_gl && !g_is_snapshot) {
        ng_resize(w, h);
    }
}

void nu_push_clip(int x, int y, int w, int h) {
    if (g_use_gl && !g_is_snapshot) {
        ng_push_clip(x, y, w, h);
        return;
    }
    if (!g_cr) return;
    cairo_save(g_cr);
    cairo_rectangle(g_cr, x, y, w, h);
    cairo_clip(g_cr);
}

void nu_pop_clip(void) {
    if (g_use_gl && !g_is_snapshot) {
        ng_pop_clip();
        return;
    }
    if (!g_cr) return;
    cairo_restore(g_cr);
}

void nu_push_transform(int center_x, int center_y, int translate_x, int translate_y,
                       int scale_milli, int rotate_milli) {
    if (g_use_gl && !g_is_snapshot) {
        ng_push_transform(center_x, center_y, translate_x, translate_y,
                          scale_milli, rotate_milli);
        return;
    }
    if (!g_cr) return;
    naxui_affine_t m = naxui_affine_from_transform(
        center_x, center_y, translate_x, translate_y, scale_milli, rotate_milli);
    cairo_matrix_t matrix = {
        (double) m.a / (double) NAXUI_TRANSFORM_SCALE,
        (double) m.b / (double) NAXUI_TRANSFORM_SCALE,
        (double) m.c / (double) NAXUI_TRANSFORM_SCALE,
        (double) m.d / (double) NAXUI_TRANSFORM_SCALE,
        (double) m.tx,
        (double) m.ty,
    };
    cairo_save(g_cr);
    cairo_transform(g_cr, &matrix);
    g_cairo_transform_depth += 1;
}

void nu_pop_transform(void) {
    if (g_use_gl && !g_is_snapshot) {
        ng_pop_transform();
        return;
    }
    if (!g_cr) return;
    if (g_cairo_transform_depth > 0) {
        cairo_restore(g_cr);
        g_cairo_transform_depth -= 1;
    }
}

void nu_push_affine(int a, int b, int c, int d, int tx, int ty) {
    if (g_use_gl && !g_is_snapshot) {
        ng_push_affine(a, b, c, d, tx, ty);
        return;
    }
    if (!g_cr) return;
    // core/layout.n stores affine coefficients in 1e6 fixed point; tx/ty are
    // already screen pixels.
    cairo_matrix_t matrix = {
        (double) a / (double) NAXUI_TRANSFORM_SCALE,
        (double) b / (double) NAXUI_TRANSFORM_SCALE,
        (double) c / (double) NAXUI_TRANSFORM_SCALE,
        (double) d / (double) NAXUI_TRANSFORM_SCALE,
        (double) tx,
        (double) ty,
    };
    cairo_save(g_cr);
    cairo_transform(g_cr, &matrix);
    g_cairo_transform_depth += 1;
}

void nu_pop_affine(void) {
    nu_pop_transform();
}

int nu_transform_supported(void) {
    return 1;
}

// GTK3 owns the X11 window, so publish the same semantic property on its
// underlying X11 window when GDK is running on X11. Wayland keeps the JSON in
// the process buffer; there is no X11 property to write.
static int gtk_publish_a11y_x11(const char *json) {
    if (!json || !g_gtk_window || !gtk_widget_get_window || !gdk_display_get_default ||
        !g_type_check_instance_is_a || !gdk_x11_display_get_type ||
        !gdk_x11_display_get_xdisplay || !gdk_x11_window_get_xid) {
        return 0;
    }
    void *display = gdk_display_get_default();
    if (!display || !g_type_check_instance_is_a(display, gdk_x11_display_get_type())) {
        return 0;
    }
    void *gdk_window = gtk_widget_get_window(g_gtk_window);
    if (!gdk_window) return 0;
    Display *dpy = (Display *) gdk_x11_display_get_xdisplay(display);
    Window xid = (Window) gdk_x11_window_get_xid(gdk_window);
    if (!dpy || !xid) return 0;
    Atom prop = XInternAtom(dpy, "_NAXUI_A11Y", False);
    XChangeProperty(dpy, xid, prop, XA_STRING, 8, PropModeReplace,
                    (const unsigned char *) json, (int) strlen(json));
    XFlush(dpy);
    return 1;
}

void nu_set_a11y_json(const char *json) {
    if (!json) return;
    snprintf(g_a11y_json, sizeof(g_a11y_json), "%s", json);
    if (g_gtk_active) {
        gtk_publish_a11y_x11(json);
#ifdef NAXUI_GTK_A11Y
        nax_gtk_set_a11y_json(json);
#endif
        return;
    }
    if (!g_dpy || !g_win) return;
    Atom prop = XInternAtom(g_dpy, "_NAXUI_A11Y", False);
    XChangeProperty(g_dpy, g_win, prop, XA_STRING, 8, PropModeReplace,
                    (const unsigned char *) json, (int) strlen(json));
    XFlush(g_dpy);
}

void nu_set_a11y_selection(const char *path, int byte_anchor, int byte_caret,
                           int active) {
#ifdef NAXUI_GTK_A11Y
    if (g_gtk_active) {
        nax_gtk_set_a11y_selection(path, byte_anchor, byte_caret, active);
        return;
    }
#endif
    (void) path;
    (void) byte_anchor;
    (void) byte_caret;
    (void) active;
}

void nu_close(void) {
    nax_hotkey_shutdown();
    if (g_use_gtk) {
        for (int id = 0; id < NU_MAX_WINDOWS; ++id) {
            if (g_windows[id].open) {
                nu_window_close(id);
            } else if (g_windows[id].gtk_active) {
                nax_select_slot(id);
                if (g_gtk_area && gtk_gl_area_make_current) {
                    gtk_gl_area_make_current(g_gtk_area);
                }
                ng_select_window(id);
                ng_close();
                if (g_gtk_window && gtk_widget_destroy) {
                    g_closing_window = id;
                    gtk_widget_destroy(g_gtk_window);
                    g_closing_window = -1;
                }
                if (g_gtk_im && g_object_unref) g_object_unref(g_gtk_im);
                g_windows[id].gtk_window = NULL;
                g_windows[id].gtk_area = NULL;
                g_windows[id].gtk_im = NULL;
                g_windows[id].gtk_active = 0;
            }
        }
        while (gtk_events_pending && gtk_main_iteration_do &&
               gtk_events_pending()) {
            gtk_main_iteration_do(0);
        }
        memset(g_windows, 0, sizeof(g_windows));
        g_window_count = 0;
        g_event_window = -1;
        g_current_window = 0;
        ng_select_window(0);
        g_use_gtk = 0;
        g_use_gl = 0;
        g_linux_backend = NAXUI_LINUX_BACKEND_NONE;
        g_event = 0;
        return;
    }
    g_window_count = 0;
    nax_select_slot(0);
    g_windows[0].title[0] = 0;
    if (g_ic) XDestroyIC(g_ic);
    if (g_im) XCloseIM(g_im);
    if (g_use_gl) {
        ng_close();
        g_use_gl = 0;
    }
    if (g_cr) cairo_destroy(g_cr);
    if (g_surface) cairo_surface_destroy(g_surface);
    if (g_dpy) {
        XDestroyWindow(g_dpy, g_win);
        XCloseDisplay(g_dpy);
    }
    g_cr = NULL;
    g_surface = NULL;
    g_cairo_transform_depth = 0;
    g_dpy = NULL;
    g_win = 0;
    g_ic = NULL;
    g_im = NULL;
    g_windows[0].open = 0;
    g_windows[0].width = 0;
    g_windows[0].height = 0;
    g_windows[0].title[0] = 0;
    g_windows[0].mode = NU_WINDOW_MODE_RESTORED;
    g_windows[0].borderless = 0;
    g_event_window = -1;
    g_linux_backend = NAXUI_LINUX_BACKEND_NONE;
}
