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

#include "image.h"

typedef struct _cairo cairo_t;
typedef struct _cairo_surface cairo_surface_t;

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

#define CAIRO_FORMAT_ARGB32 0
#define CAIRO_FONT_WEIGHT_NORMAL 0
#define CAIRO_FONT_WEIGHT_BOLD 1
#define CAIRO_FONT_SLANT_NORMAL 0
#define CAIRO_LINE_CAP_ROUND 1

// Windowed GPU renderer, implemented in gl.c. These calls are no-ops unless
// ng_open() successfully created an EGL window surface.
int ng_open(void *display, unsigned long window, int w, int h);
int ng_open_external(int w, int h, int desktop_gl);
void ng_clear(int rgb);
void ng_rect(int x, int y, int w, int h, int rgb, int alpha, int radius);
void ng_stroke(int x, int y, int w, int h, int rgb, int alpha, int radius, int width);
void ng_line(int x1, int y1, int x2, int y2, int rgb, int alpha, int width);
void ng_text(int x, int y, const char *text, int size, int bold, int rgb, int alpha);
void ng_flush_text(void);
int ng_image(int x, int y, int w, int h, const char *path, int opacity);
void ng_resize(int w, int h);
void ng_push_clip(int x, int y, int w, int h);
void ng_pop_clip(void);
void ng_present(void);
void ng_close(void);

#ifdef NAXUI_GTK_A11Y
void *nax_gtk_area_new(void);
void nax_gtk_set_a11y_json(const char *json);
void nax_gtk_prepare_a11y(void);
#endif

static Display *g_dpy = NULL;
static Window g_win = 0;
static cairo_surface_t *g_surface = NULL;
static cairo_t *g_cr = NULL;
static int g_is_snapshot = 0;
static int g_use_gl = 0;
static int g_use_gtk = 0;
static int g_event = 0;
static int g_event_x = 0;
static int g_event_y = 0;
static int g_event_width = 0;
static int g_event_height = 0;
static int g_event_key = 0;
static int g_event_scroll = 0;
static char g_event_text[65536];
static int g_event_shift = 0;
static int g_event_ctrl = 0;
static int g_event_alt = 0;
static int g_width = 0;
static int g_height = 0;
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
typedef int (*PFN_gtk_events_pending)(void);
typedef int (*PFN_gtk_main_iteration_do)(int);
typedef void *(*PFN_gtk_gl_area_new)(void);
typedef void (*PFN_gtk_gl_area_set_has_depth_buffer)(void *, gboolean);
typedef void (*PFN_gtk_gl_area_make_current)(void *);
typedef void *(*PFN_gtk_gl_area_get_error)(void *);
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

static void *g_gtk_lib = NULL;
static void *g_gdk_lib = NULL;
static void *g_gobject_lib = NULL;
static void *g_glib_lib = NULL;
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
static PFN_gtk_events_pending gtk_events_pending;
static PFN_gtk_main_iteration_do gtk_main_iteration_do;
static PFN_gtk_gl_area_new gtk_gl_area_new;
static PFN_gtk_gl_area_set_has_depth_buffer gtk_gl_area_set_has_depth_buffer;
static PFN_gtk_gl_area_make_current gtk_gl_area_make_current;
static PFN_gtk_gl_area_get_error gtk_gl_area_get_error;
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

static int g_gtk_active = 0;
static void *g_gtk_window = NULL;
static void *g_gtk_area = NULL;
static void *g_gtk_im = NULL;
static GdkAtom g_gtk_clipboard_atom = NULL;
static char g_a11y_json[65536];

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
    GTK_SYM(g_gtk_lib, gtk_events_pending);
    GTK_SYM(g_gtk_lib, gtk_main_iteration_do);
    GTK_SYM(g_gtk_lib, gtk_gl_area_new);
    GTK_SYM(g_gtk_lib, gtk_gl_area_set_has_depth_buffer);
    GTK_SYM(g_gtk_lib, gtk_gl_area_make_current);
    GTK_SYM(g_gtk_lib, gtk_gl_area_get_error);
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
    GTK_SYM(g_gobject_lib, g_signal_connect_data);
    GTK_SYM(g_gobject_lib, g_object_unref);
    GTK_SYM(g_glib_lib, g_free);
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
    (void) data;
    if (!text) return;
    gtk_copy_event_text(text);
    g_event = 6;
}

static void gtk_commit_cb(void *context, const char *text, void *data) {
    (void) data;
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
    if (gtk_im_context_reset) gtk_im_context_reset(context);
    g_event = 4;
}

static void gtk_preedit_changed_cb(void *context, void *data) {
    (void) data;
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
    (void) data;
    if (!area || !gtk_gl_area_make_current) return 0;
    gtk_gl_area_make_current(area);
    if (gtk_gl_area_get_error && gtk_gl_area_get_error(area)) {
        fprintf(stderr, "native: GtkGLArea context is not available\n");
        return 0;
    }
    ng_present();
    return 1;
}

static gboolean gtk_key_cb(void *widget, void *event, void *data) {
    (void) widget;
    (void) data;
    if (!event) return 0;
    if (g_gtk_im && gtk_im_context_filter_keypress(g_gtk_im, event)) {
        return 1;
    }
    guint key = 0;
    GdkModifierType state = 0;
    if (!gdk_event_get_keyval(event, &key)) return 0;
    if (gdk_event_get_state) gdk_event_get_state(event, &state);
    g_event_shift = (state & 1) ? 1 : 0;
    g_event_ctrl = (state & 4) ? 1 : 0;
    g_event_alt = (state & 8) ? 1 : 0;
    g_event = 3;
    g_event_key = 0;
    if (key == 0xff51) g_event_key = 1001;
    else if (key == 0xff53) g_event_key = 1002;
    else if (key == 0xff50) g_event_key = 1003;
    else if (key == 0xff57) g_event_key = 1004;
    else if (key == 0xff52) g_event_key = 1005;
    else if (key == 0xff54) g_event_key = 1006;
    else if (key == 0xff55) g_event_key = 1008;
    else if (key == 0xff56) g_event_key = 1009;
    else if (key == 0xffff) g_event_key = 1007;
    else if (key == 0xff08) g_event_key = 8;
    else if (key == 0xff09) g_event_key = 9;
    else if (key == 0xff1b) g_event_key = 27;
    else if (key == 0xff0d) g_event_key = 13;
    else if ((state & 4) && (key == 'a' || key == 'A')) g_event_key = 1010;
    else if ((state & 4) && (key == 'c' || key == 'C')) g_event_key = 1020;
    else if ((state & 4) && (key == 'x' || key == 'X')) g_event_key = 1021;
    else if ((state & 4) && (key == 'v' || key == 'V')) g_event_key = 1022;
    if (g_event_key == 0) {
        g_event = 0;
        return 1;
    }
    return 1;
}

static gboolean gtk_button_cb(void *widget, void *event, void *data) {
    (void) widget;
    (void) data;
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
    if (button == 1) {
        g_event = 1;
        return 1;
    }
    if (button == 4 || button == 5) {
        g_event = 5;
        g_event_scroll = button == 4 ? 40 : -40;
        return 1;
    }
    return 0;
}

static gboolean gtk_scroll_cb(void *widget, void *event, void *data) {
    (void) widget;
    (void) data;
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
    g_event = 5;
    g_event_x = (int) x;
    g_event_y = (int) y;
    g_event_shift = 0;
    g_event_ctrl = 0;
    g_event_alt = 0;
    return 1;
}

static void gtk_destroy_cb(void *widget, void *data) {
    (void) widget;
    (void) data;
    g_event = 2;
}

static void gtk_size_allocate_cb(void *widget, GdkRectangle *alloc, void *data) {
    (void) widget;
    (void) data;
    if (!alloc || alloc->width < 1 || alloc->height < 1) return;
    if (alloc->width == g_width && alloc->height == g_height) return;
    g_width = alloc->width;
    g_height = alloc->height;
    g_event_width = alloc->width;
    g_event_height = alloc->height;
    g_event = 7;
}

static gboolean gtk_focus_in_cb(void *widget, void *event, void *data) {
    (void) widget;
    (void) event;
    (void) data;
    if (g_gtk_im) gtk_im_context_focus_in(g_gtk_im);
    return 0;
}

static gboolean gtk_focus_out_cb(void *widget, void *event, void *data) {
    (void) widget;
    (void) event;
    (void) data;
    if (g_gtk_im) gtk_im_context_focus_out(g_gtk_im);
    return 0;
}

static int gtk_open(int w, int h, const char *title) {
    if (!gtk_load_libs()) return 0;
    if (!gtk_init_check(NULL, NULL)) {
        fprintf(stderr, "native: GTK3 init failed\n");
        return 0;
    }
    g_gtk_im = gtk_im_multicontext_new();
    g_gtk_window = gtk_window_new(0);
    if (!g_gtk_window) return 0;
#ifdef NAXUI_GTK_A11Y
    g_gtk_area = nax_gtk_area_new();
#else
    g_gtk_area = gtk_gl_area_new();
#endif
    if (!g_gtk_area) return 0;
    gtk_window_set_title(g_gtk_window, title ? title : "NaxUI");
    gtk_window_set_default_size(g_gtk_window, w, h);
    gtk_gl_area_set_has_depth_buffer(g_gtk_area, 0);
    gtk_widget_add_events(g_gtk_area, 256 | 1024 | 4096);
    gtk_widget_set_can_focus(g_gtk_area, 1);
    gtk_container_add(g_gtk_window, g_gtk_area);
    g_signal_connect_data(g_gtk_area, "render", (void *) gtk_draw_cb, NULL, NULL, 0);
    g_signal_connect_data(g_gtk_area, "key-press-event", (void *) gtk_key_cb, NULL, NULL, 0);
    g_signal_connect_data(g_gtk_area, "button-press-event", (void *) gtk_button_cb, NULL, NULL, 0);
    g_signal_connect_data(g_gtk_area, "scroll-event", (void *) gtk_scroll_cb, NULL, NULL, 0);
    g_signal_connect_data(g_gtk_area, "size-allocate", (void *) gtk_size_allocate_cb, NULL, NULL, 0);
    g_signal_connect_data(g_gtk_area, "focus-in-event", (void *) gtk_focus_in_cb, NULL, NULL, 0);
    g_signal_connect_data(g_gtk_area, "focus-out-event", (void *) gtk_focus_out_cb, NULL, NULL, 0);
    g_signal_connect_data(g_gtk_window, "destroy", (void *) gtk_destroy_cb, NULL, NULL, 0);
    if (g_gtk_im) {
        g_signal_connect_data(g_gtk_im, "commit", (void *) gtk_commit_cb, NULL, NULL, 0);
        g_signal_connect_data(g_gtk_im, "preedit-changed",
                              (void *) gtk_preedit_changed_cb, NULL, NULL, 0);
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

const char *nu_present_backend_name(void) {
    return g_use_gl ? "gtk3-opengl" : "gtk3-cairo";
}

const char *nu_present_backend_reason(void) {
    return g_use_gl ? "gl-pbuffer" : "cairo-fallback";
}

int nu_metal_available(void) { return 0; }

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
            gtk_clipboard_request_text(clipboard, (void *) gtk_clipboard_text_cb, NULL);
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
            g_is_snapshot = 0;
            const char *display_name = NULL;
            if (gdk_display_get_default && gdk_display_get_name) {
                void *display = gdk_display_get_default();
                if (display) display_name = gdk_display_get_name(display);
            }
            fprintf(stderr, "native: GTK3 + GtkGLArea window backend (%s)\n",
                    display_name ? display_name : "unknown display");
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
        if (force_gtk) {
            fprintf(stderr, "native: GTK3 backend unavailable\n");
            return 0;
        }
    }
    g_dpy = XOpenDisplay(NULL);
    if (!g_dpy) return 0;
    int screen = DefaultScreen(g_dpy);
    g_win = XCreateSimpleWindow(g_dpy, RootWindow(g_dpy, screen), 0, 0, w, h, 1,
                                BlackPixel(g_dpy, screen), WhitePixel(g_dpy, screen));
    XStoreName(g_dpy, g_win, title ? title : "NaxUI");
    Atom wm_delete = XInternAtom(g_dpy, "WM_DELETE_WINDOW", False);
    XSetWMProtocols(g_dpy, g_win, &wm_delete, 1);
    XSelectInput(g_dpy, g_win, ExposureMask | ButtonPressMask | StructureNotifyMask | KeyPressMask | FocusChangeMask);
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
        fprintf(stderr, "native: EGL/GLES2 window backend\n");
        g_is_snapshot = 0;
        return 1;
    }
    g_surface = cairo_xlib_surface_create(g_dpy, g_win, DefaultVisual(g_dpy, screen), w, h);
    g_cr = cairo_create(g_surface);
    fprintf(stderr, "native: Cairo window backend\n");
    g_is_snapshot = 0;
    return 1;
}

int nu_snapshot_begin(int w, int h) {
    g_width = w;
    g_height = h;
    g_is_snapshot = 1;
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
    if (!g_cr || !path || w <= 0 || h <= 0 || opacity <= 0) return 0;
    naxui_image_t decoded;
    if (!naxui_image_decode(path, &decoded)) return 0;
    size_t count = (size_t) decoded.width * (size_t) decoded.height;
    if (count == 0 || count > 268435456U) return 0;
    unsigned char *pixels = (unsigned char *) malloc(count * 4U);
    if (!pixels) return 0;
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
            continue;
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
            g_event_key = 0;
            g_event_text[0] = 0;
            if (sym == XK_Left) g_event_key = 1001;
            else if (sym == XK_Right) g_event_key = 1002;
            else if (sym == XK_Home) g_event_key = 1003;
            else if (sym == XK_End) g_event_key = 1004;
            else if (sym == XK_Up) g_event_key = 1005;
            else if (sym == XK_Down) g_event_key = 1006;
            else if (sym == XK_Page_Up) g_event_key = 1008;
            else if (sym == XK_Page_Down) g_event_key = 1009;
            else if (sym == XK_Delete) g_event_key = 1007;
            else if (sym == XK_BackSpace) g_event_key = 8;
            else if (sym == XK_Tab) g_event_key = 9;
            else if (sym == XK_Escape) g_event_key = 27;
            else if (sym == XK_Return) g_event_key = 13;
            else if ((e.xkey.state & ControlMask) && (sym == XK_a || sym == XK_A)) g_event_key = 1010;
            else if ((e.xkey.state & ControlMask) && (sym == XK_c || sym == XK_C)) g_event_key = 1020;
            else if ((e.xkey.state & ControlMask) && (sym == XK_x || sym == XK_X)) g_event_key = 1021;
            else if ((e.xkey.state & ControlMask) && (sym == XK_v || sym == XK_V)) g_event_key = 1022;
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
int nu_event_shift(void) { return g_event_shift; }
int nu_event_ctrl(void) { return g_event_ctrl; }
int nu_event_alt(void) { return g_event_alt; }
const char *nu_event_text(void) { return g_event_text; }

#ifdef NAXUI_GTK_A11Y
void nax_gtk_a11y_activate(int x, int y) {
    if (!g_gtk_active) return;
    g_event_x = x;
    g_event_y = y;
    g_event_shift = 0;
    g_event_ctrl = 0;
    g_event_alt = 0;
    g_event = 1;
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
    (void) path;
    (void) byte_anchor;
    (void) byte_caret;
    (void) active;
}

void nu_close(void) {
    if (g_use_gtk) {
        if (g_gtk_area && gtk_gl_area_make_current) {
            gtk_gl_area_make_current(g_gtk_area);
        }
        ng_close();
        if (g_gtk_im && gtk_im_context_set_client_window) {
            gtk_im_context_set_client_window(g_gtk_im, NULL);
        }
        if (g_gtk_window && gtk_widget_destroy) gtk_widget_destroy(g_gtk_window);
        if (g_gtk_im) {
            if (g_object_unref) g_object_unref(g_gtk_im);
        }
        while (gtk_events_pending && gtk_main_iteration_do &&
               gtk_events_pending()) {
            gtk_main_iteration_do(0);
        }
        g_gtk_window = NULL;
        g_gtk_area = NULL;
        g_gtk_im = NULL;
        g_gtk_active = 0;
        g_use_gtk = 0;
        g_use_gl = 0;
        g_event = 0;
        return;
    }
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
    g_dpy = NULL;
    g_win = 0;
    g_ic = NULL;
    g_im = NULL;
}
