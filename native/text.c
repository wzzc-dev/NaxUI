// Shared text metrics and rendering for the native/GPU backends.
//
// Pango and PangoCairo are loaded with dlopen so NaxUI still builds without
// development headers. Pango gives real font advances (including CJK fallback);
// Cairo's toy text API remains as a last-resort fallback.

#include <dlfcn.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

typedef struct _cairo cairo_t;
typedef struct _cairo_surface cairo_surface_t;
typedef struct _PangoLayout PangoLayout;
typedef struct _PangoFontDescription PangoFontDescription;

typedef struct {
    int x;
    int y;
    int width;
    int height;
} PangoRectangle;

typedef struct {
    double x_bearing;
    double y_bearing;
    double width;
    double height;
    double x_advance;
    double y_advance;
} cairo_text_extents_t;

extern cairo_surface_t *cairo_image_surface_create(int format, int width, int height);
extern unsigned char *cairo_image_surface_get_data(cairo_surface_t *);
extern cairo_t *cairo_create(cairo_surface_t *);
extern void cairo_destroy(cairo_t *);
extern void cairo_surface_destroy(cairo_surface_t *);
extern void cairo_surface_flush(cairo_surface_t *);
extern void cairo_surface_mark_dirty(cairo_surface_t *);
extern void cairo_save(cairo_t *);
extern void cairo_restore(cairo_t *);
extern void cairo_set_source_rgba(cairo_t *, double, double, double, double);
extern void cairo_paint(cairo_t *);
extern void cairo_move_to(cairo_t *, double, double);
extern void cairo_show_text(cairo_t *, const char *);
extern void cairo_select_font_face(cairo_t *, const char *, int, int);
extern void cairo_set_font_size(cairo_t *, double);
extern void cairo_text_extents(cairo_t *, const char *, cairo_text_extents_t *);

#define CAIRO_FORMAT_ARGB32 0
#define CAIRO_FONT_WEIGHT_NORMAL 0
#define CAIRO_FONT_WEIGHT_BOLD 1
#define CAIRO_FONT_SLANT_NORMAL 0
#define CAIRO_FONT_SLANT_ITALIC 2
#define PANGO_SCALE 1024.0
#define PANGO_WEIGHT_NORMAL 400
#define PANGO_WEIGHT_BOLD 700
#define PANGO_STYLE_NORMAL 0
#define PANGO_STYLE_ITALIC 2

typedef PangoFontDescription *(*PFN_pango_font_description_new)(void);
typedef void (*PFN_pango_font_description_set_family)(PangoFontDescription *, const char *);
typedef void (*PFN_pango_font_description_set_absolute_size)(PangoFontDescription *, double);
typedef void (*PFN_pango_font_description_set_weight)(PangoFontDescription *, int);
typedef void (*PFN_pango_font_description_set_style)(PangoFontDescription *, int);
typedef void (*PFN_pango_font_description_free)(PangoFontDescription *);
typedef PangoLayout *(*PFN_pango_cairo_create_layout)(cairo_t *);
typedef void (*PFN_pango_layout_set_text)(PangoLayout *, const char *, int);
typedef void (*PFN_pango_layout_set_font_description)(PangoLayout *, PangoFontDescription *);
typedef void (*PFN_pango_layout_get_extents)(PangoLayout *, PangoRectangle *, PangoRectangle *);
typedef void (*PFN_pango_cairo_show_layout)(cairo_t *, PangoLayout *);
typedef void (*PFN_g_object_unref)(void *);

static void *g_pango_lib = NULL;
static void *g_pangocairo_lib = NULL;
static void *g_gobject_lib = NULL;
static PFN_pango_font_description_new pango_font_description_new;
static PFN_pango_font_description_set_family pango_font_description_set_family;
static PFN_pango_font_description_set_absolute_size pango_font_description_set_absolute_size;
static PFN_pango_font_description_set_weight pango_font_description_set_weight;
static PFN_pango_font_description_set_style pango_font_description_set_style;
static PFN_pango_font_description_free pango_font_description_free;
static PFN_pango_cairo_create_layout pango_cairo_create_layout;
static PFN_pango_layout_set_text pango_layout_set_text;
static PFN_pango_layout_set_font_description pango_layout_set_font_description;
static PFN_pango_layout_get_extents pango_layout_get_extents;
static PFN_pango_cairo_show_layout pango_cairo_show_layout;
static PFN_g_object_unref g_object_unref;
static int g_text_init_done = 0;
static int g_pango_ready = 0;
static cairo_surface_t *g_measure_surface = NULL;
static cairo_t *g_measure_cr = NULL;

static int load_pango(void) {
    if (g_text_init_done) return g_pango_ready;
    g_text_init_done = 1;
    g_pangocairo_lib = dlopen("libpangocairo-1.0.so.0", RTLD_NOW | RTLD_GLOBAL);
    g_pango_lib = dlopen("libpango-1.0.so.0", RTLD_NOW | RTLD_GLOBAL);
    g_gobject_lib = dlopen("libgobject-2.0.so.0", RTLD_NOW | RTLD_GLOBAL);
    if (!g_pangocairo_lib || !g_pango_lib || !g_gobject_lib) return 0;

#define LOAD(lib, var, sym) \
    do { *(void **) (&var) = dlsym(lib, sym); if (!var) return 0; } while (0)
    LOAD(g_pango_lib, pango_font_description_new, "pango_font_description_new");
    LOAD(g_pango_lib, pango_font_description_set_family,
         "pango_font_description_set_family");
    LOAD(g_pango_lib, pango_font_description_set_absolute_size,
         "pango_font_description_set_absolute_size");
    LOAD(g_pango_lib, pango_font_description_set_weight,
         "pango_font_description_set_weight");
    LOAD(g_pango_lib, pango_font_description_set_style,
         "pango_font_description_set_style");
    LOAD(g_pango_lib, pango_font_description_free, "pango_font_description_free");
    LOAD(g_pangocairo_lib, pango_cairo_create_layout, "pango_cairo_create_layout");
    LOAD(g_pango_lib, pango_layout_set_text, "pango_layout_set_text");
    LOAD(g_pango_lib, pango_layout_set_font_description,
         "pango_layout_set_font_description");
    LOAD(g_pango_lib, pango_layout_get_extents, "pango_layout_get_extents");
    LOAD(g_pangocairo_lib, pango_cairo_show_layout, "pango_cairo_show_layout");
    LOAD(g_gobject_lib, g_object_unref, "g_object_unref");
#undef LOAD
    g_pango_ready = 1;
    return 1;
}

static int ensure_measure_context(void) {
    if (g_measure_cr) return 1;
    g_measure_surface = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, 1, 1);
    if (!g_measure_surface) return 0;
    g_measure_cr = cairo_create(g_measure_surface);
    return g_measure_cr != NULL;
}

static PangoLayout *make_layout(cairo_t *cr, const char *text, int size, int bold,
                                int italic) {
    if (!cr || !text || size <= 0 || !load_pango()) return NULL;
    PangoFontDescription *desc = pango_font_description_new();
    if (!desc) return NULL;
    pango_font_description_set_family(desc, "Noto Sans CJK SC");
    pango_font_description_set_absolute_size(desc, size * PANGO_SCALE);
    pango_font_description_set_weight(desc, bold ? PANGO_WEIGHT_BOLD : PANGO_WEIGHT_NORMAL);
    pango_font_description_set_style(desc, italic ? PANGO_STYLE_ITALIC : PANGO_STYLE_NORMAL);
    PangoLayout *layout = pango_cairo_create_layout(cr);
    if (!layout) {
        pango_font_description_free(desc);
        return NULL;
    }
    pango_layout_set_font_description(layout, desc);
    pango_layout_set_text(layout, text, -1);
    pango_font_description_free(desc);
    return layout;
}

static void layout_extents(PangoLayout *layout, int *width, int *height) {
    PangoRectangle ink;
    PangoRectangle logical;
    pango_layout_get_extents(layout, &ink, &logical);
    *width = (logical.width + (int) PANGO_SCALE - 1) / (int) PANGO_SCALE;
    *height = (logical.height + (int) PANGO_SCALE - 1) / (int) PANGO_SCALE;
    if (*width < 1) *width = 1;
    if (*height < 1) *height = 1;
}

static int layout_metrics(PangoLayout *layout, int *ascent, int *descent) {
    PangoRectangle ink;
    PangoRectangle logical;
    int scale = (int) PANGO_SCALE;
    pango_layout_get_extents(layout, &ink, &logical);
    *ascent = (-logical.y + scale - 1) / scale;
    *descent = (logical.height + logical.y + scale - 1) / scale;
    if (*ascent < 0) *ascent = 0;
    if (*descent < 0) *descent = 0;
    if (*ascent == 0 && *descent == 0) return 0;
    return 1;
}

static int ntx_measure_text_impl(const char *text, int size, int bold, int italic) {
    if (!text || size <= 0) return 0;
    if (load_pango() && ensure_measure_context()) {
        PangoLayout *layout = make_layout(g_measure_cr, text, size, bold, italic);
        if (layout) {
            int width = 0;
            int height = 0;
            layout_extents(layout, &width, &height);
            g_object_unref(layout);
            return width;
        }
    }
    if (!ensure_measure_context()) return 0;
    cairo_select_font_face(g_measure_cr, "Noto Sans CJK SC",
                           italic ? CAIRO_FONT_SLANT_ITALIC : CAIRO_FONT_SLANT_NORMAL,
                           bold ? CAIRO_FONT_WEIGHT_BOLD : CAIRO_FONT_WEIGHT_NORMAL);
    cairo_set_font_size(g_measure_cr, size);
    cairo_text_extents_t extents;
    cairo_text_extents(g_measure_cr, text, &extents);
    if (extents.width <= 0) return 0;
    return (int) (extents.x_advance + 0.5);
}

int ntx_measure_text(const char *text, int size, int bold) {
    return ntx_measure_text_impl(text, size, bold, 0);
}

int nu_measure_text(const char *text, int size, int bold) {
    return ntx_measure_text(text, size, bold);
}

int nu_measure_text_styled(const char *text, int size, int bold, int italic,
                           int selector) {
    if (selector == 0) return ntx_measure_text_impl(text, size, bold, italic);
    if (selector != 1 && selector != 2) return -1;
    if (!text || !text[0] || size <= 0) return -1;
    if (load_pango() && ensure_measure_context()) {
        PangoLayout *layout = make_layout(g_measure_cr, text, size, bold, italic);
        if (layout) {
            int ascent = 0;
            int descent = 0;
            int ok = layout_metrics(layout, &ascent, &descent);
            g_object_unref(layout);
            if (!ok) return -1;
            return selector == 1 ? ascent : descent;
        }
    }
    return -1;
}

int nu_measure_text_metric(const char *text, int size, int bold, int selector) {
    if (selector == 0) return ntx_measure_text(text, size, bold);
    if (selector != 1 && selector != 2) return -1;
    if (!text || !text[0] || size <= 0) return -1;
    if (load_pango() && ensure_measure_context()) {
        PangoLayout *layout = make_layout(g_measure_cr, text, size, bold, 0);
        if (layout) {
            int ascent = 0;
            int descent = 0;
            int ok = layout_metrics(layout, &ascent, &descent);
            g_object_unref(layout);
            if (!ok) return -1;
            return selector == 1 ? ascent : descent;
        }
    }
    // Real font metrics are required for BASELINE. Do not invent a ratio when
    // Pango is unavailable; core falls back to START for this row.
    return -1;
}

static void ntx_draw_text_impl(cairo_t *cr, const char *text, int x, int y,
                               int size, int bold, int italic, int rgb, int alpha) {
    if (!cr || !text || size <= 0) return;
    double r = ((rgb >> 16) & 255) / 255.0;
    double g = ((rgb >> 8) & 255) / 255.0;
    double b = (rgb & 255) / 255.0;
    cairo_set_source_rgba(cr, r, g, b, alpha / 255.0);
    if (load_pango()) {
        PangoLayout *layout = make_layout(cr, text, size, bold, italic);
        if (layout) {
            cairo_move_to(cr, x, y);
            pango_cairo_show_layout(cr, layout);
            g_object_unref(layout);
            return;
        }
    }
    cairo_select_font_face(cr, "Noto Sans CJK SC",
                           italic ? CAIRO_FONT_SLANT_ITALIC : CAIRO_FONT_SLANT_NORMAL,
                           bold ? CAIRO_FONT_WEIGHT_BOLD : CAIRO_FONT_WEIGHT_NORMAL);
    cairo_set_font_size(cr, size);
    cairo_move_to(cr, x, y + size * 0.84);
    cairo_show_text(cr, text);
}

void ntx_draw_text(cairo_t *cr, const char *text, int x, int y, int size, int bold,
                   int rgb, int alpha) {
    ntx_draw_text_impl(cr, text, x, y, size, bold, 0, rgb, alpha);
}

void ntx_draw_text_styled(cairo_t *cr, const char *text, int x, int y, int size,
                          int bold, int italic, int rgb, int alpha) {
    ntx_draw_text_impl(cr, text, x, y, size, bold, italic, rgb, alpha);
}

// Render one text run to a premultiplied RGBA image for the GL texture cache.
// The returned buffer is owned by the caller.
int ntx_render_text_styled(const char *text, int size, int bold, int italic,
                           int rgb, int alpha, unsigned char **pixels,
                           int *out_w, int *out_h) {
    *pixels = NULL;
    *out_w = 0;
    *out_h = 0;
    if (!text || text[0] == 0 || size <= 0 || alpha <= 0) return 0;
    if (!load_pango() || !ensure_measure_context()) return 0;

    PangoLayout *probe = make_layout(g_measure_cr, text, size, bold, italic);
    if (!probe) return 0;
    int width = 0;
    int height = 0;
    layout_extents(probe, &width, &height);
    g_object_unref(probe);
    if (width > 4096) width = 4096;
    if (height > 512) height = 512;
    int pad = 2;
    int ow = width + pad * 2;
    int oh = height + pad * 2;
    unsigned char *buf = (unsigned char *) calloc((size_t) ow * oh * 4, 1);
    if (!buf) return 0;
    cairo_surface_t *surface =
        cairo_image_surface_create(CAIRO_FORMAT_ARGB32, ow, oh);
    if (!surface) {
        free(buf);
        return 0;
    }
    cairo_surface_mark_dirty(surface);
    cairo_t *cr = cairo_create(surface);
    cairo_set_source_rgba(cr, 0, 0, 0, 0);
    cairo_paint(cr);
    ntx_draw_text_impl(cr, text, pad, pad, size, bold, italic, rgb, alpha);
    cairo_destroy(cr);
    cairo_surface_flush(surface);
    unsigned char *src = (unsigned char *) cairo_image_surface_get_data(surface);
    if (src) memcpy(buf, src, (size_t) ow * oh * 4);
    cairo_surface_destroy(surface);
    for (int i = 0; i < ow * oh; ++i) {
        unsigned char b = buf[i * 4];
        buf[i * 4] = buf[i * 4 + 2];
        buf[i * 4 + 2] = b;
    }
    *pixels = buf;
    *out_w = ow;
    *out_h = oh;
    return 1;
}

int ntx_render_text(const char *text, int size, int bold, int rgb, int alpha,
                    unsigned char **pixels, int *out_w, int *out_h) {
    return ntx_render_text_styled(text, size, bold, 0, rgb, alpha, pixels,
                                  out_w, out_h);
}
