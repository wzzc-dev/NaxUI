// Shared text metrics and rendering for the native/GPU backends.
//
// Pango and PangoCairo are loaded with dlopen so NaxUI still builds without
// development headers. Pango gives real font advances (including CJK fallback);
// Cairo's toy text API remains as a last-resort fallback.

#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct _cairo cairo_t;
typedef struct _cairo_surface cairo_surface_t;
typedef struct _PangoLayout PangoLayout;
typedef struct _PangoFontDescription PangoFontDescription;
typedef struct _FcConfig FcConfig;
typedef struct _FcPattern FcPattern;
typedef struct _FcObjectSet FcObjectSet;
typedef unsigned char FcChar8;

typedef struct {
    int nfont;
    int sfont;
    FcPattern **fonts;
} FcFontSet;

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
extern int cairo_image_surface_get_stride(cairo_surface_t *);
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
typedef int (*PFN_FcInit)(void);
typedef FcPattern *(*PFN_FcPatternCreate)(void);
typedef int (*PFN_FcPatternAddBool)(FcPattern *, const char *, int);
typedef FcObjectSet *(*PFN_FcObjectSetCreate)(void);
typedef int (*PFN_FcObjectSetAdd)(FcObjectSet *, const char *);
typedef FcFontSet *(*PFN_FcFontList)(FcConfig *, FcPattern *, FcObjectSet *);
typedef int (*PFN_FcPatternGetString)(FcPattern *, const char *, int, FcChar8 **);
typedef void (*PFN_FcFontSetDestroy)(FcFontSet *);
typedef void (*PFN_FcObjectSetDestroy)(FcObjectSet *);
typedef void (*PFN_FcPatternDestroy)(FcPattern *);

static void *g_pango_lib = NULL;
static void *g_pangocairo_lib = NULL;
static void *g_gobject_lib = NULL;
static void *g_fontconfig_lib = NULL;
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
static PFN_FcInit fc_init;
static PFN_FcPatternCreate fc_pattern_create;
static PFN_FcPatternAddBool fc_pattern_add_bool;
static PFN_FcObjectSetCreate fc_object_set_create;
static PFN_FcObjectSetAdd fc_object_set_add;
static PFN_FcFontList fc_font_list;
static PFN_FcPatternGetString fc_pattern_get_string;
static PFN_FcFontSetDestroy fc_font_set_destroy;
static PFN_FcObjectSetDestroy fc_object_set_destroy;
static PFN_FcPatternDestroy fc_pattern_destroy;
static int g_text_init_done = 0;
static int g_pango_ready = 0;
static int g_fontconfig_init_done = 0;
static int g_fontconfig_ready = 0;
static cairo_surface_t *g_measure_surface = NULL;
static cairo_t *g_measure_cr = NULL;

#define NUX_BASE_FONT_FAMILY "Noto Sans CJK SC"
#define NUX_COLOR_EMOJI_PROBE "\xF0\x9F\x98\x80"

enum {
    NUX_COLOR_EMOJI_UNAVAILABLE = 0,
    NUX_COLOR_EMOJI_MONOCHROME,
    NUX_COLOR_EMOJI_FALLBACK,
    NUX_COLOR_EMOJI_COLOR,
};

static char g_font_family[640] = NUX_BASE_FONT_FAMILY;
static char g_color_emoji_family[256] = "";
static char g_color_emoji_file[512] = "";
static int g_color_detect_done = 0;
static int g_color_probed = 0;
static int g_color_state = NUX_COLOR_EMOJI_UNAVAILABLE;
static int g_color_logged = 0;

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

static int load_fontconfig(void) {
    if (g_fontconfig_ready) return 1;
    if (g_fontconfig_init_done) return 0;
    g_fontconfig_init_done = 1;
    g_fontconfig_lib = dlopen("libfontconfig.so.1", RTLD_NOW | RTLD_LOCAL);
    if (!g_fontconfig_lib) return 0;

#define LOAD_FC(var, sym) \
    do { *(void **) (&var) = dlsym(g_fontconfig_lib, sym); if (!var) return 0; } while (0)
    LOAD_FC(fc_init, "FcInit");
    LOAD_FC(fc_pattern_create, "FcPatternCreate");
    LOAD_FC(fc_pattern_add_bool, "FcPatternAddBool");
    LOAD_FC(fc_object_set_create, "FcObjectSetCreate");
    LOAD_FC(fc_object_set_add, "FcObjectSetAdd");
    LOAD_FC(fc_font_list, "FcFontList");
    LOAD_FC(fc_pattern_get_string, "FcPatternGetString");
    LOAD_FC(fc_font_set_destroy, "FcFontSetDestroy");
    LOAD_FC(fc_object_set_destroy, "FcObjectSetDestroy");
    LOAD_FC(fc_pattern_destroy, "FcPatternDestroy");
#undef LOAD_FC
    if (!fc_init()) return 0;
    g_fontconfig_ready = 1;
    return 1;
}

static int choose_color_emoji_font(void) {
    if (!load_fontconfig()) return 0;
    FcPattern *pattern = fc_pattern_create();
    FcObjectSet *objects = fc_object_set_create();
    if (!pattern || !objects) {
        if (objects) fc_object_set_destroy(objects);
        if (pattern) fc_pattern_destroy(pattern);
        return 0;
    }
    if (!fc_pattern_add_bool(pattern, "color", 1) ||
        !fc_object_set_add(objects, "family") ||
        !fc_object_set_add(objects, "file")) {
        fc_object_set_destroy(objects);
        fc_pattern_destroy(pattern);
        return 0;
    }
    FcFontSet *fonts = fc_font_list(NULL, pattern, objects);
    int chosen = -1;
    if (fonts) {
        for (int i = 0; i < fonts->nfont; ++i) {
            FcChar8 *family = NULL;
            if (fc_pattern_get_string(fonts->fonts[i], "family", 0, &family) != 0 ||
                !family || !family[0]) {
                continue;
            }
            if (chosen < 0) chosen = i;
            const char *name = (const char *) family;
            if (strcmp(name, "Noto Color Emoji") == 0 ||
                strcmp(name, "Segoe UI Emoji") == 0 ||
                strcmp(name, "Apple Color Emoji") == 0 ||
                strstr(name, "Emoji") != NULL) {
                chosen = i;
                break;
            }
        }
        if (chosen >= 0) {
            FcChar8 *family = NULL;
            FcChar8 *file = NULL;
            fc_pattern_get_string(fonts->fonts[chosen], "family", 0, &family);
            fc_pattern_get_string(fonts->fonts[chosen], "file", 0, &file);
            if (family) {
                snprintf(g_color_emoji_family, sizeof(g_color_emoji_family), "%s",
                         (const char *) family);
            }
            if (file) {
                snprintf(g_color_emoji_file, sizeof(g_color_emoji_file), "%s",
                         (const char *) file);
            }
        }
        fc_font_set_destroy(fonts);
    }
    fc_object_set_destroy(objects);
    fc_pattern_destroy(pattern);
    return chosen >= 0;
}

static void select_font_family(void) {
    if (g_color_emoji_family[0]) {
        snprintf(g_font_family, sizeof(g_font_family), "%s,%s",
                 NUX_BASE_FONT_FAMILY, g_color_emoji_family);
    } else {
        snprintf(g_font_family, sizeof(g_font_family), "%s",
                 NUX_BASE_FONT_FAMILY);
    }
}

static void init_color_emoji(void) {
    if (g_color_detect_done) return;
    g_color_detect_done = 1;
    if (!load_pango()) {
        g_color_state = NUX_COLOR_EMOJI_UNAVAILABLE;
        select_font_family();
        return;
    }
    if (!choose_color_emoji_font()) {
        g_color_state = NUX_COLOR_EMOJI_MONOCHROME;
        select_font_family();
        return;
    }
    g_color_state = NUX_COLOR_EMOJI_FALLBACK;
    select_font_family();
}

static int ensure_measure_context(void) {
    if (g_measure_cr) return 1;
    g_measure_surface = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, 1, 1);
    if (!g_measure_surface) return 0;
    g_measure_cr = cairo_create(g_measure_surface);
    return g_measure_cr != NULL;
}

// Weight is the CSS integer scale, which is also the scale Pango uses, so the
// value goes straight through; 0 and anything under regular falls back to 400.
static int pango_weight(int weight) {
    if (weight < 100 || weight > 900) return PANGO_WEIGHT_NORMAL;
    return weight;
}

static int cairo_is_bold(int weight) {
    return weight >= 600;
}

static PangoLayout *make_layout_raw(cairo_t *cr, const char *text, int size,
                                    int bold, int italic) {
    if (!cr || !text || size <= 0) return NULL;
    PangoFontDescription *desc = pango_font_description_new();
    if (!desc) return NULL;
    pango_font_description_set_family(desc, g_font_family);
    pango_font_description_set_absolute_size(desc, size * PANGO_SCALE);
    pango_font_description_set_weight(desc, pango_weight(bold));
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

static void layout_extents(PangoLayout *layout, int *width, int *height);

static int probe_color_emoji(void) {
    const char *text = NUX_COLOR_EMOJI_PROBE;
    if (!ensure_measure_context()) return 0;
    PangoLayout *layout = make_layout_raw(g_measure_cr, text, 64, 0, 0);
    if (!layout) return 0;
    int width = 0;
    int height = 0;
    layout_extents(layout, &width, &height);
    int ow = width + 4;
    int oh = height + 4;
    if (ow < 8) ow = 8;
    if (oh < 8) oh = 8;
    cairo_surface_t *surface =
        cairo_image_surface_create(CAIRO_FORMAT_ARGB32, ow, oh);
    cairo_t *cr = surface ? cairo_create(surface) : NULL;
    int saturated = 0;
    if (surface && cr) {
        cairo_set_source_rgba(cr, 0, 0, 0, 0);
        cairo_paint(cr);
        cairo_set_source_rgba(cr, 1, 1, 1, 1);
        cairo_move_to(cr, 2, 2);
        pango_cairo_show_layout(cr, layout);
        cairo_surface_flush(surface);
        unsigned char *data =
            (unsigned char *) cairo_image_surface_get_data(surface);
        int stride = cairo_image_surface_get_stride(surface);
        if (data) {
            for (int y = 0; y < oh; ++y) {
                for (int x = 0; x < ow; ++x) {
                    int offset = y * stride + x * 4;
                    int blue = data[offset + 0];
                    int green = data[offset + 1];
                    int red = data[offset + 2];
                    int alpha = data[offset + 3];
                    int high = red > green ? red : green;
                    if (blue > high) high = blue;
                    int low = red < green ? red : green;
                    if (blue < low) low = blue;
                    if (alpha > 0 && high > 64 && high - low > 24) saturated += 1;
                }
            }
        }
    }
    if (cr) cairo_destroy(cr);
    if (surface) cairo_surface_destroy(surface);
    g_object_unref(layout);
    return saturated >= 32;
}

static const char *color_state_name(int state) {
    switch (state) {
        case NUX_COLOR_EMOJI_COLOR:
            return "color";
        case NUX_COLOR_EMOJI_FALLBACK:
            return "fallback";
        case NUX_COLOR_EMOJI_MONOCHROME:
            return "monochrome";
        default:
            return "unavailable";
    }
}

static void log_color_emoji_state(int state) {
    if (g_color_logged) return;
    g_color_logged = 1;
    fprintf(stderr,
            "native: color-emoji state=%s font=\"%s\" file=\"%s\"\n",
            color_state_name(state), g_color_emoji_family,
            g_color_emoji_file);
}

const char *ntx_color_emoji_state(void) {
    init_color_emoji();
    if (!g_color_probed) {
        g_color_probed = 1;
        if (g_color_state == NUX_COLOR_EMOJI_FALLBACK &&
            probe_color_emoji()) {
            g_color_state = NUX_COLOR_EMOJI_COLOR;
        }
        log_color_emoji_state(g_color_state);
    }
    return color_state_name(g_color_state);
}

const char *ntx_color_emoji_font(void) {
    (void) ntx_color_emoji_state();
    return g_color_emoji_family;
}

const char *ntx_color_emoji_font_path(void) {
    (void) ntx_color_emoji_state();
    return g_color_emoji_file;
}

static PangoLayout *make_layout(cairo_t *cr, const char *text, int size, int bold,
                                int italic) {
    if (!cr || !text || size <= 0 || !load_pango()) return NULL;
    (void) ntx_color_emoji_state();
    return make_layout_raw(cr, text, size, bold, italic);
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
                           cairo_is_bold(bold) ? CAIRO_FONT_WEIGHT_BOLD : CAIRO_FONT_WEIGHT_NORMAL);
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

// The cap box is a property of the font, not of the string: selector 3 is the
// height of an uppercase stem and selector 4 is the distance from the top of
// the line box the renderer draws from down to the top of that stem. Pango
// exposes no cap metric, so both come from the ink box of "H" on the same
// layout the renderer draws from, and both are rounded to whole pixels.
static int layout_cap_metrics(PangoLayout *layout, int *cap, int *offset) {
    PangoRectangle ink;
    PangoRectangle logical;
    int scale = (int) PANGO_SCALE;
    pango_layout_get_extents(layout, &ink, &logical);
    if (ink.height <= 0) return 0;
    *cap = (ink.height + scale / 2) / scale;
    *offset = (ink.y - logical.y + scale / 2) / scale;
    if (*offset < 0) *offset = 0;
    if (*cap < 1) return 0;
    return 1;
}

int nu_measure_text_metric(const char *text, int size, int bold, int selector) {
    if (selector == 0) return ntx_measure_text(text, size, bold);
    if (selector != 1 && selector != 2 && selector != 3 && selector != 4) return -1;
    if (size <= 0) return -1;
    // The cap selectors answer before the empty-text guard: the glyph shape
    // does not change the font, so any string resolves the same cap box.
    if (selector == 3 || selector == 4) {
        if (load_pango() && ensure_measure_context()) {
            PangoLayout *probe = make_layout(g_measure_cr, "H", size, bold, 0);
            if (probe) {
                int cap = 0;
                int offset = 0;
                int ok = layout_cap_metrics(probe, &cap, &offset);
                g_object_unref(probe);
                if (!ok) return -1;
                return selector == 3 ? cap : offset;
            }
        }
        return -1;
    }
    if (!text || !text[0]) return -1;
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
                           cairo_is_bold(bold) ? CAIRO_FONT_WEIGHT_BOLD : CAIRO_FONT_WEIGHT_NORMAL);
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
