// NaxUI GPU backend. Rectangles and lines are batched into one GLES2 draw;
// text is composited with Pango after the GPU readback. EGL/GLES are loaded
// dynamically so the package builds on systems without development headers.

#define _POSIX_C_SOURCE 200809L

#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>

#include "../native/image.h"
#include "../native/platform.h"

typedef void *EGLDisplay;
typedef void *EGLSurface;
typedef void *EGLContext;
typedef void *EGLConfig;
typedef int EGLint;
typedef unsigned int EGLenum;

typedef unsigned int GLenum;
typedef unsigned int GLuint;
typedef int GLint;
typedef int GLsizei;
typedef float GLfloat;
typedef unsigned char GLubyte;
typedef unsigned int GLbitfield;

#define EGL_DEFAULT_DISPLAY ((void *) 0)
#define EGL_NONE 0x3038
#define EGL_SURFACE_TYPE 0x3033
#define EGL_PBUFFER_BIT 0x0001
#define EGL_RENDERABLE_TYPE 0x3040
#define EGL_OPENGL_ES2_BIT 0x0004
#define EGL_RED_SIZE 0x3024
#define EGL_GREEN_SIZE 0x3025
#define EGL_BLUE_SIZE 0x3026
#define EGL_ALPHA_SIZE 0x3028
#define EGL_WIDTH 0x3057
#define EGL_HEIGHT 0x3056
#define EGL_CONTEXT_CLIENT_VERSION 0x3098
#define EGL_PLATFORM_SURFACELESS_MESA 0x31DD

#define GL_COLOR_BUFFER_BIT 0x00004000
#define GL_TRIANGLES 0x0004
#define GL_FLOAT 0x1406
#define GL_FALSE 0
#define GL_ARRAY_BUFFER 0x8892
#define GL_STATIC_DRAW 0x88E4
#define GL_VERTEX_SHADER 0x8B31
#define GL_FRAGMENT_SHADER 0x8B30
#define GL_BLEND 0x0BE2
#define GL_SRC_ALPHA 0x0302
#define GL_ONE_MINUS_SRC_ALPHA 0x0303
#define GL_RGBA 0x1908
#define GL_UNSIGNED_BYTE 0x1401
#define GL_SCISSOR_TEST 0x0C11
#define GL_TEXTURE_2D 0x0DE1
#define GL_TEXTURE_MIN_FILTER 0x2801
#define GL_TEXTURE_MAG_FILTER 0x2800
#define GL_TEXTURE_WRAP_S 0x2802
#define GL_TEXTURE_WRAP_T 0x2803
#define GL_LINEAR 0x2601
#define GL_CLAMP_TO_EDGE 0x812F
#define GL_FRAMEBUFFER 0x8D40
#define GL_COLOR_ATTACHMENT0 0x8CE0
#define GL_FRAMEBUFFER_COMPLETE 0x8CD5

typedef EGLDisplay (*PFN_eglGetDisplay)(void *);
typedef EGLDisplay (*PFN_eglGetPlatformDisplayEXT)(EGLenum, void *, const EGLint *);
typedef EGLDisplay (*PFN_eglGetPlatformDisplay)(EGLenum, void *, const EGLint *);
typedef void *(*PFN_eglGetProcAddress)(const char *);
typedef int (*PFN_eglInitialize)(EGLDisplay, EGLint *, EGLint *);
typedef int (*PFN_eglChooseConfig)(EGLDisplay, const EGLint *, EGLConfig *, EGLint, EGLint *);
typedef EGLSurface (*PFN_eglCreatePbufferSurface)(EGLDisplay, EGLConfig, const EGLint *);
typedef EGLContext (*PFN_eglCreateContext)(EGLDisplay, EGLConfig, EGLContext, const EGLint *);
typedef int (*PFN_eglMakeCurrent)(EGLDisplay, EGLSurface, EGLSurface, EGLContext);
typedef int (*PFN_eglTerminate)(EGLDisplay);
typedef int (*PFN_eglDestroySurface)(EGLDisplay, EGLSurface);
typedef int (*PFN_eglDestroyContext)(EGLDisplay, EGLContext);
typedef int (*PFN_eglGetError)(void);

typedef void (*PFN_glViewport)(int, int, int, int);
typedef void (*PFN_glClearColor)(float, float, float, float);
typedef void (*PFN_glClear)(GLbitfield);
typedef void (*PFN_glEnable)(GLenum);
typedef void (*PFN_glDisable)(GLenum);
typedef void (*PFN_glBlendFunc)(GLenum, GLenum);
typedef GLuint (*PFN_glCreateShader)(GLenum);
typedef void (*PFN_glShaderSource)(GLuint, int, const char *const *, const int *);
typedef void (*PFN_glCompileShader)(GLuint);
typedef void (*PFN_glGetShaderiv)(GLuint, GLenum, int *);
typedef GLuint (*PFN_glCreateProgram)(void);
typedef void (*PFN_glAttachShader)(GLuint, GLuint);
typedef void (*PFN_glLinkProgram)(GLuint);
typedef void (*PFN_glGetProgramiv)(GLuint, GLenum, int *);
typedef void (*PFN_glUseProgram)(GLuint);
typedef GLint (*PFN_glGetAttribLocation)(GLuint, const char *);
typedef void (*PFN_glGenBuffers)(int, GLuint *);
typedef void (*PFN_glBindBuffer)(GLenum, GLuint);
typedef void (*PFN_glBufferData)(GLenum, intptr_t, const void *, GLenum);
typedef void (*PFN_glEnableVertexAttribArray)(GLuint);
typedef void (*PFN_glVertexAttribPointer)(GLuint, int, GLenum, unsigned char, int, const void *);
typedef void (*PFN_glDrawArrays)(GLenum, int, int);
typedef void (*PFN_glFinish)(void);
typedef void (*PFN_glReadPixels)(int, int, int, int, GLenum, GLenum, void *);
typedef void (*PFN_glScissor)(int, int, int, int);
typedef void (*PFN_glGenTextures)(int, GLuint *);
typedef void (*PFN_glBindTexture)(GLenum, GLuint);
typedef void (*PFN_glTexImage2D)(GLenum, int, int, int, int, int, GLenum, GLenum, const void *);
typedef void (*PFN_glTexParameteri)(GLenum, GLenum, int);
typedef void (*PFN_glGenFramebuffers)(int, GLuint *);
typedef void (*PFN_glBindFramebuffer)(GLenum, GLuint);
typedef void (*PFN_glFramebufferTexture2D)(GLenum, GLenum, GLenum, GLuint, int);
typedef GLenum (*PFN_glCheckFramebufferStatus)(GLenum);
typedef void (*PFN_glDeleteFramebuffers)(int, const GLuint *);
typedef void (*PFN_glDeleteTextures)(int, const GLuint *);

typedef struct _cairo cairo_t;
typedef struct _cairo_surface cairo_surface_t;

extern cairo_t *cairo_create(cairo_surface_t *);
extern void cairo_destroy(cairo_t *);
extern void cairo_surface_destroy(cairo_surface_t *);
extern cairo_surface_t *cairo_image_surface_create(int format, int width, int height);
extern cairo_surface_t *cairo_image_surface_create_for_data(unsigned char *data, int format,
                                                            int width, int height, int stride);
extern int cairo_surface_write_to_png(cairo_surface_t *, const char *);
extern void cairo_surface_flush(cairo_surface_t *);
extern void cairo_surface_mark_dirty(cairo_surface_t *);
extern void cairo_set_source_rgba(cairo_t *, double, double, double, double);
extern void cairo_paint(cairo_t *);
extern void cairo_rectangle(cairo_t *, double, double, double, double);
extern void cairo_fill(cairo_t *);
extern void cairo_arc(cairo_t *, double, double, double, double, double);
extern void cairo_close_path(cairo_t *);
extern void cairo_set_line_width(cairo_t *, double);
extern void cairo_set_line_cap(cairo_t *, int);
extern void cairo_stroke(cairo_t *);
extern void cairo_move_to(cairo_t *, double, double);
extern void cairo_line_to(cairo_t *, double, double);
extern void cairo_show_text(cairo_t *, const char *);
extern void cairo_select_font_face(cairo_t *, const char *, int, int);
extern void cairo_set_font_size(cairo_t *, double);
extern void cairo_save(cairo_t *);
extern void cairo_restore(cairo_t *);
extern void cairo_clip(cairo_t *);
extern void cairo_translate(cairo_t *, double, double);
extern void cairo_scale(cairo_t *, double, double);
extern void cairo_set_source_surface(cairo_t *, cairo_surface_t *, double, double);
extern void cairo_paint_with_alpha(cairo_t *, double);

void ntx_draw_text(cairo_t *cr, const char *text, int x, int y, int size, int bold,
                   int rgb, int alpha);

#define CAIRO_FORMAT_ARGB32 0
#define CAIRO_FONT_WEIGHT_NORMAL 0
#define CAIRO_FONT_WEIGHT_BOLD 1
#define CAIRO_FONT_SLANT_NORMAL 0
#define CAIRO_LINE_CAP_ROUND 1

#define MAX_SHAPES 4096
#define MAX_TEXTS 2048
#define MAX_IMAGES 128
#define MAX_CLIPS 32

typedef struct {
    const char *name;
    int capacity;
    unsigned long dropped;
    int reported;
} nu_gpu_drop_counter_t;

static nu_gpu_drop_counter_t g_gpu_drop_counters[NAXUI_DROP_RESOURCE_COUNT] = {
    {"shapes", MAX_SHAPES, 0, 0},
    {"texts", MAX_TEXTS, 0, 0},
    {"images", MAX_IMAGES, 0, 0},
    {"clips", MAX_CLIPS, 0, 0},
};

unsigned long nu_gpu_drop_count(int resource) {
    if (resource < 0 || resource >= NAXUI_DROP_RESOURCE_COUNT) return 0;
    return g_gpu_drop_counters[resource].dropped;
}

int nu_gpu_drop_capacity(int resource) {
    if (resource < 0 || resource >= NAXUI_DROP_RESOURCE_COUNT) return 0;
    return g_gpu_drop_counters[resource].capacity;
}

const char *nu_gpu_drop_resource_name(int resource) {
    if (resource < 0 || resource >= NAXUI_DROP_RESOURCE_COUNT) return NULL;
    return g_gpu_drop_counters[resource].name;
}

void nu_gpu_drop_print(void) {
    unsigned long total = 0;
    for (int i = 0; i < NAXUI_DROP_RESOURCE_COUNT; ++i) {
        total += g_gpu_drop_counters[i].dropped;
    }
    if (total == 0) return;
    fprintf(stderr,
            "native: GPU dropped primitives: shapes=%lu texts=%lu images=%lu clips=%lu\n",
            g_gpu_drop_counters[NAXUI_DROP_SHAPES].dropped,
            g_gpu_drop_counters[NAXUI_DROP_TEXTS].dropped,
            g_gpu_drop_counters[NAXUI_DROP_IMAGES].dropped,
            g_gpu_drop_counters[NAXUI_DROP_CLIPS].dropped);
}

#if defined(__GNUC__) || defined(__clang__)
__attribute__((destructor))
#endif
static void nu_gpu_drop_on_exit(void) {
    nu_gpu_drop_print();
}

static void nu_gpu_note_drop(int resource) {
    if (resource < 0 || resource >= NAXUI_DROP_RESOURCE_COUNT) return;
    nu_gpu_drop_counter_t *counter = &g_gpu_drop_counters[resource];
    counter->dropped += 1;
    if (!counter->reported) {
        counter->reported = 1;
        fprintf(stderr,
                "native: GPU capacity exceeded: resource=%s capacity=%d dropped=%lu\n",
                counter->name, counter->capacity, counter->dropped);
    }
}

typedef struct {
    int is_line;
    int x, y, w, h;
    int x2, y2, width;
    int radius;
    int rgb, alpha;
    int clip_x, clip_y, clip_w, clip_h;
} shape_t;

typedef struct {
    int x, y, size, bold, rgb, alpha;
    int clip_x, clip_y, clip_w, clip_h;
    char *text;
} text_cmd_t;

typedef struct {
    int x, y, w, h;
} rect_t;

typedef struct {
    int x, y, w, h;
    int opacity;
    int clip_x, clip_y, clip_w, clip_h;
    char *path;
} image_cmd_t;

static void *g_egl_lib = NULL;
static void *g_gles_lib = NULL;
static PFN_eglGetDisplay egl_get_display;
static PFN_eglGetPlatformDisplayEXT egl_get_platform_display;
static PFN_eglGetPlatformDisplay egl_get_platform_display_core;
static PFN_eglInitialize egl_initialize;
static PFN_eglChooseConfig egl_choose_config;
static PFN_eglCreatePbufferSurface egl_create_pbuffer;
static PFN_eglCreateContext egl_create_context;
static PFN_eglMakeCurrent egl_make_current;
static PFN_eglTerminate egl_terminate;
static PFN_eglDestroySurface egl_destroy_surface;
static PFN_eglDestroyContext egl_destroy_context;

static PFN_glViewport gl_viewport;
static PFN_glClearColor gl_clear_color;
static PFN_glClear gl_clear;
static PFN_glEnable gl_enable;
static PFN_glDisable gl_disable;
static PFN_glBlendFunc gl_blend_func;
static PFN_glCreateShader gl_create_shader;
static PFN_glShaderSource gl_shader_source;
static PFN_glCompileShader gl_compile_shader;
static PFN_glGetShaderiv gl_get_shaderiv;
static PFN_glCreateProgram gl_create_program;
static PFN_glAttachShader gl_attach_shader;
static PFN_glLinkProgram gl_link_program;
static PFN_glGetProgramiv gl_get_programiv;
static PFN_glUseProgram gl_use_program;
static PFN_glGetAttribLocation gl_get_attrib_location;
static PFN_glGenBuffers gl_gen_buffers;
static PFN_glBindBuffer gl_bind_buffer;
static PFN_glBufferData gl_buffer_data;
static PFN_glEnableVertexAttribArray gl_enable_attrib;
static PFN_glVertexAttribPointer gl_vertex_attrib;
static PFN_glDrawArrays gl_draw_arrays;
static PFN_glFinish gl_finish;
static PFN_glReadPixels gl_read_pixels;
static PFN_glScissor gl_scissor;
static PFN_glGenTextures gl_gen_textures;
static PFN_glBindTexture gl_bind_texture;
static PFN_glTexImage2D gl_tex_image_2d;
static PFN_glTexParameteri gl_tex_parameteri;
static PFN_glGenFramebuffers gl_gen_framebuffers;
static PFN_glBindFramebuffer gl_bind_framebuffer;
static PFN_glFramebufferTexture2D gl_framebuffer_texture_2d;
static PFN_glCheckFramebufferStatus gl_check_framebuffer_status;
static PFN_glDeleteFramebuffers gl_delete_framebuffers;
static PFN_glDeleteTextures gl_delete_textures;

static int g_width = 0;
static int g_height = 0;
static int g_gpu = 0;
static int g_fallback = 0;
static int g_rgb = 0xffffff;
static int g_shape_count = 0;
static int g_text_count = 0;
static int g_image_count = 0;
static int g_clip_count = 0;
static rect_t g_clips[MAX_CLIPS];
static shape_t g_shapes[MAX_SHAPES];
static text_cmd_t g_texts[MAX_TEXTS];
static image_cmd_t g_images[MAX_IMAGES];
static GLuint g_program = 0;
static GLuint g_vbo = 0;
static GLint g_attrib = 0;
static float *g_vertices = NULL;
static int g_vertex_count = 0;
static EGLDisplay g_display = NULL;
static EGLSurface g_surface = NULL;
static EGLContext g_context = NULL;
static GLuint g_fbo = 0;
static GLuint g_fbo_texture = 0;
static cairo_surface_t *g_cairo_surface = NULL;
static cairo_t *g_cr = NULL;
static unsigned char *g_pixels = NULL;

#ifndef NAXUI_TEST_NO_DSO_HANDLE
void *__dso_handle = 0;
#endif

static void *load_symbol(void *lib, const char *name) {
    return lib ? dlsym(lib, name) : NULL;
}

static int load_egl(void) {
    if (g_egl_lib) return 1;
    g_egl_lib = dlopen("libEGL.so.1", RTLD_NOW);
    if (!g_egl_lib) return 0;
    egl_get_display = (PFN_eglGetDisplay) load_symbol(g_egl_lib, "eglGetDisplay");
    egl_get_platform_display = (PFN_eglGetPlatformDisplayEXT) load_symbol(g_egl_lib, "eglGetPlatformDisplayEXT");
    egl_get_platform_display_core = (PFN_eglGetPlatformDisplay) load_symbol(g_egl_lib, "eglGetPlatformDisplay");
    {
        PFN_eglGetProcAddress get_proc =
            (PFN_eglGetProcAddress) load_symbol(g_egl_lib, "eglGetProcAddress");
        if (!egl_get_platform_display && get_proc) {
            egl_get_platform_display =
                (PFN_eglGetPlatformDisplayEXT) get_proc("eglGetPlatformDisplayEXT");
        }
    }
    egl_initialize = (PFN_eglInitialize) load_symbol(g_egl_lib, "eglInitialize");
    egl_choose_config = (PFN_eglChooseConfig) load_symbol(g_egl_lib, "eglChooseConfig");
    egl_create_pbuffer = (PFN_eglCreatePbufferSurface) load_symbol(g_egl_lib, "eglCreatePbufferSurface");
    egl_create_context = (PFN_eglCreateContext) load_symbol(g_egl_lib, "eglCreateContext");
    egl_make_current = (PFN_eglMakeCurrent) load_symbol(g_egl_lib, "eglMakeCurrent");
    egl_terminate = (PFN_eglTerminate) load_symbol(g_egl_lib, "eglTerminate");
    egl_destroy_surface = (PFN_eglDestroySurface) load_symbol(g_egl_lib, "eglDestroySurface");
    egl_destroy_context = (PFN_eglDestroyContext) load_symbol(g_egl_lib, "eglDestroyContext");
    return egl_get_display && egl_initialize && egl_choose_config && egl_create_pbuffer &&
           egl_create_context && egl_make_current;
}

static int load_gles(void) {
    if (g_gles_lib) return 1;
    g_gles_lib = dlopen("libGLESv2.so.2", RTLD_NOW);
    if (!g_gles_lib) return 0;
    gl_viewport = (PFN_glViewport) load_symbol(g_gles_lib, "glViewport");
    gl_clear_color = (PFN_glClearColor) load_symbol(g_gles_lib, "glClearColor");
    gl_clear = (PFN_glClear) load_symbol(g_gles_lib, "glClear");
    gl_enable = (PFN_glEnable) load_symbol(g_gles_lib, "glEnable");
    gl_disable = (PFN_glDisable) load_symbol(g_gles_lib, "glDisable");
    gl_blend_func = (PFN_glBlendFunc) load_symbol(g_gles_lib, "glBlendFunc");
    gl_create_shader = (PFN_glCreateShader) load_symbol(g_gles_lib, "glCreateShader");
    gl_shader_source = (PFN_glShaderSource) load_symbol(g_gles_lib, "glShaderSource");
    gl_compile_shader = (PFN_glCompileShader) load_symbol(g_gles_lib, "glCompileShader");
    gl_get_shaderiv = (PFN_glGetShaderiv) load_symbol(g_gles_lib, "glGetShaderiv");
    gl_create_program = (PFN_glCreateProgram) load_symbol(g_gles_lib, "glCreateProgram");
    gl_attach_shader = (PFN_glAttachShader) load_symbol(g_gles_lib, "glAttachShader");
    gl_link_program = (PFN_glLinkProgram) load_symbol(g_gles_lib, "glLinkProgram");
    gl_get_programiv = (PFN_glGetProgramiv) load_symbol(g_gles_lib, "glGetProgramiv");
    gl_use_program = (PFN_glUseProgram) load_symbol(g_gles_lib, "glUseProgram");
    gl_get_attrib_location = (PFN_glGetAttribLocation) load_symbol(g_gles_lib, "glGetAttribLocation");
    gl_gen_buffers = (PFN_glGenBuffers) load_symbol(g_gles_lib, "glGenBuffers");
    gl_bind_buffer = (PFN_glBindBuffer) load_symbol(g_gles_lib, "glBindBuffer");
    gl_buffer_data = (PFN_glBufferData) load_symbol(g_gles_lib, "glBufferData");
    gl_enable_attrib = (PFN_glEnableVertexAttribArray) load_symbol(g_gles_lib, "glEnableVertexAttribArray");
    gl_vertex_attrib = (PFN_glVertexAttribPointer) load_symbol(g_gles_lib, "glVertexAttribPointer");
    gl_draw_arrays = (PFN_glDrawArrays) load_symbol(g_gles_lib, "glDrawArrays");
    gl_finish = (PFN_glFinish) load_symbol(g_gles_lib, "glFinish");
    gl_read_pixels = (PFN_glReadPixels) load_symbol(g_gles_lib, "glReadPixels");
    gl_scissor = (PFN_glScissor) load_symbol(g_gles_lib, "glScissor");
    gl_gen_textures = (PFN_glGenTextures) load_symbol(g_gles_lib, "glGenTextures");
    gl_bind_texture = (PFN_glBindTexture) load_symbol(g_gles_lib, "glBindTexture");
    gl_tex_image_2d = (PFN_glTexImage2D) load_symbol(g_gles_lib, "glTexImage2D");
    gl_tex_parameteri = (PFN_glTexParameteri) load_symbol(g_gles_lib, "glTexParameteri");
    gl_gen_framebuffers = (PFN_glGenFramebuffers) load_symbol(g_gles_lib, "glGenFramebuffers");
    gl_bind_framebuffer = (PFN_glBindFramebuffer) load_symbol(g_gles_lib, "glBindFramebuffer");
    gl_framebuffer_texture_2d = (PFN_glFramebufferTexture2D) load_symbol(g_gles_lib, "glFramebufferTexture2D");
    gl_check_framebuffer_status = (PFN_glCheckFramebufferStatus) load_symbol(g_gles_lib, "glCheckFramebufferStatus");
    gl_delete_framebuffers = (PFN_glDeleteFramebuffers) load_symbol(g_gles_lib, "glDeleteFramebuffers");
    gl_delete_textures = (PFN_glDeleteTextures) load_symbol(g_gles_lib, "glDeleteTextures");
    return gl_viewport && gl_clear_color && gl_clear && gl_create_shader && gl_shader_source &&
           gl_compile_shader && gl_create_program && gl_attach_shader && gl_link_program &&
           gl_use_program && gl_get_attrib_location && gl_gen_buffers && gl_bind_buffer &&
           gl_buffer_data && gl_enable_attrib && gl_vertex_attrib && gl_draw_arrays &&
           gl_finish && gl_read_pixels && gl_scissor && gl_gen_textures && gl_bind_texture &&
           gl_tex_image_2d && gl_tex_parameteri && gl_gen_framebuffers && gl_bind_framebuffer &&
           gl_framebuffer_texture_2d && gl_check_framebuffer_status;
}

static EGLDisplay open_display(void) {
    EGLDisplay display = egl_get_display ? egl_get_display(EGL_DEFAULT_DISPLAY) : NULL;
    EGLint major = 0, minor = 0;
    if (display && egl_initialize(display, &major, &minor)) {
        return display;
    }
    if (egl_get_platform_display_core) {
        display = egl_get_platform_display_core(EGL_PLATFORM_SURFACELESS_MESA,
                                               EGL_DEFAULT_DISPLAY, NULL);
        if (display && egl_initialize(display, &major, &minor)) {
            return display;
        }
    }
    if (egl_get_platform_display) {
        display = egl_get_platform_display(EGL_PLATFORM_SURFACELESS_MESA, NULL, NULL);
        if (display && egl_initialize(display, &major, &minor)) {
            return display;
        }
    }
    return NULL;
}

static void set_rgb(cairo_t *cr, int rgb, int alpha) {
    cairo_set_source_rgba(cr, ((rgb >> 16) & 255) / 255.0, ((rgb >> 8) & 255) / 255.0,
                          (rgb & 255) / 255.0, alpha / 255.0);
}

static int draw_cairo_image(cairo_t *cr, int x, int y, int w, int h,
                            const char *path, int opacity) {
    naxui_image_t decoded;
    if (!cr || !path || w <= 0 || h <= 0 || opacity <= 0) return 0;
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
    cairo_save(cr);
    cairo_rectangle(cr, x, y, w, h);
    cairo_clip(cr);
    cairo_translate(cr, x, y);
    cairo_scale(cr, (double) w / decoded.width, (double) h / decoded.height);
    cairo_set_source_surface(cr, image, 0, 0);
    cairo_paint_with_alpha(cr, opacity / 255.0);
    cairo_restore(cr);
    cairo_surface_destroy(image);
    free(pixels);
    return 1;
}

static void rounded_path(cairo_t *cr, double x, double y, double w, double h, double r) {
    if (r <= 0) {
        cairo_rectangle(cr, x, y, w, h);
        return;
    }
    double maxr = w < h ? w / 2 : h / 2;
    if (r > maxr) r = maxr;
    cairo_move_to(cr, x + r, y);
    cairo_line_to(cr, x + w - r, y);
    cairo_arc(cr, x + w - r, y + r, r, -1.5707963267948966, 0);
    cairo_line_to(cr, x + w, y + h - r);
    cairo_arc(cr, x + w - r, y + h - r, r, 0, 1.5707963267948966);
    cairo_line_to(cr, x + r, y + h);
    cairo_arc(cr, x + r, y + h - r, r, 1.5707963267948966, 3.141592653589793);
    cairo_line_to(cr, x, y + r);
    cairo_arc(cr, x + r, y + r, r, 3.141592653589793, 4.71238898038469);
    cairo_close_path(cr);
}

static rect_t current_clip(void) {
    rect_t full = {0, 0, g_width, g_height};
    if (g_clip_count <= 0) return full;
    return g_clips[g_clip_count - 1];
}

static rect_t intersect_rect(rect_t a, rect_t b) {
    int x0 = a.x > b.x ? a.x : b.x;
    int y0 = a.y > b.y ? a.y : b.y;
    int x1 = a.x + a.w;
    int bx1 = b.x + b.w;
    if (bx1 < x1) x1 = bx1;
    int y1 = a.y + a.h;
    int by1 = b.y + b.h;
    if (by1 < y1) y1 = by1;
    if (x1 < x0) x1 = x0;
    if (y1 < y0) y1 = y0;
    rect_t out = {x0, y0, x1 - x0, y1 - y0};
    return out;
}

static GLuint compile_shader(GLenum type, const char *source) {
    GLuint shader = gl_create_shader(type);
    if (!shader) return 0;
    gl_shader_source(shader, 1, &source, NULL);
    gl_compile_shader(shader);
    int ok = 0;
    if (gl_get_shaderiv) gl_get_shaderiv(shader, 0x8B81, &ok);
    if (!ok) return 0;
    return shader;
}

static int init_program(void) {
    static const char *vertex =
        "#version 100\n"
        "attribute vec2 a_pos; attribute vec4 a_col; varying vec4 v_col;"
        "void main(){v_col=a_col;gl_Position=vec4(a_pos,0.0,1.0);}";
    static const char *fragment =
        "#version 100\n"
        "precision mediump float; varying vec4 v_col;"
        "void main(){gl_FragColor=v_col;}";
    GLuint vs = compile_shader(GL_VERTEX_SHADER, vertex);
    GLuint fs = compile_shader(GL_FRAGMENT_SHADER, fragment);
    if (!vs || !fs) return 0;
    g_program = gl_create_program();
    gl_attach_shader(g_program, vs);
    gl_attach_shader(g_program, fs);
    gl_link_program(g_program);
    int ok = 0;
    if (gl_get_programiv) gl_get_programiv(g_program, 0x8B82, &ok);
    if (!ok) return 0;
    gl_use_program(g_program);
    g_attrib = gl_get_attrib_location(g_program, "a_pos");
    GLint color = gl_get_attrib_location(g_program, "a_col");
    if (g_attrib < 0 || color < 0) return 0;
    if (gl_gen_buffers) gl_gen_buffers(1, &g_vbo);
    if (!g_vbo) return 0;
    gl_bind_buffer(GL_ARRAY_BUFFER, g_vbo);
    gl_enable_attrib(g_attrib);
    gl_vertex_attrib(g_attrib, 2, GL_FLOAT, GL_FALSE, 6 * (int) sizeof(float), (void *) 0);
    gl_enable_attrib(color);
    gl_vertex_attrib(color, 4, GL_FLOAT, GL_FALSE, 6 * (int) sizeof(float),
                     (void *) (2 * sizeof(float)));
    return 1;
}

static void write_vertex(float *v, int *at, double x, double y, int rgb, int alpha) {
    v[*at + 0] = (float) (2.0 * x / g_width - 1.0);
    v[*at + 1] = (float) (1.0 - 2.0 * y / g_height);
    v[*at + 2] = ((rgb >> 16) & 255) / 255.0f;
    v[*at + 3] = ((rgb >> 8) & 255) / 255.0f;
    v[*at + 4] = (rgb & 255) / 255.0f;
    v[*at + 5] = alpha / 255.0f;
    *at += 6;
}

static int begin_fbo(void);

static int begin_gpu(void) {
    if (!load_egl()) return 0;
    if (!load_gles()) return 0;
    g_display = open_display();
    if (!g_display) return 0;
    EGLint config_attrs[] = {
        EGL_SURFACE_TYPE, EGL_PBUFFER_BIT,
        EGL_RENDERABLE_TYPE, EGL_OPENGL_ES2_BIT,
        EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_ALPHA_SIZE, 8,
        EGL_NONE
    };
    EGLConfig config = NULL;
    EGLint count = 0;
    if (!egl_choose_config(g_display, config_attrs, &config, 1, &count) || count < 1) return 0;
    EGLint surface_attrs[] = {EGL_WIDTH, g_width, EGL_HEIGHT, g_height, EGL_NONE};
    g_surface = egl_create_pbuffer(g_display, config, surface_attrs);
    if (!g_surface) return 0;
    EGLint context_attrs[] = {EGL_CONTEXT_CLIENT_VERSION, 2, EGL_NONE};
    g_context = egl_create_context(g_display, config, NULL, context_attrs);
    if (!g_context) return 0;
    if (!egl_make_current(g_display, g_surface, g_surface, g_context)) return 0;
    if (!init_program()) return 0;
    if (!begin_fbo()) return 0;
    gl_viewport(0, 0, g_width, g_height);
    gl_enable(GL_BLEND);
    gl_blend_func(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA);
    return 1;
}

static void begin_fallback(void) {
    g_fallback = 1;
    g_cairo_surface = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, g_width, g_height);
    g_cr = cairo_create(g_cairo_surface);
}

// Surfaceless EGL on Mesa cannot read the default pbuffer back, so rendering
// goes into an RGBA texture attached to a framebuffer object.
static int begin_fbo(void) {
    gl_gen_textures(1, &g_fbo_texture);
    if (!g_fbo_texture) return 0;
    gl_bind_texture(GL_TEXTURE_2D, g_fbo_texture);
    gl_tex_parameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    gl_tex_parameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    gl_tex_parameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    gl_tex_parameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    gl_tex_image_2d(GL_TEXTURE_2D, 0, GL_RGBA, g_width, g_height, 0,
                    GL_RGBA, GL_UNSIGNED_BYTE, NULL);
    gl_gen_framebuffers(1, &g_fbo);
    if (!g_fbo) return 0;
    gl_bind_framebuffer(GL_FRAMEBUFFER, g_fbo);
    gl_framebuffer_texture_2d(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D,
                              g_fbo_texture, 0);
    return gl_check_framebuffer_status(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE;
}

int nu_gpu_available(void) {
    if (!load_egl() || !load_gles()) return 0;
    EGLDisplay d = open_display();
    if (!d) return 0;
    if (egl_terminate) egl_terminate(d);
    return 1;
}

int nu_gpu_begin(int w, int h) {
    for (int i = 0; i < g_image_count; ++i) {
        free(g_images[i].path);
        g_images[i].path = NULL;
    }
    g_width = w;
    g_height = h;
    g_shape_count = 0;
    g_text_count = 0;
    g_image_count = 0;
    g_clip_count = 0;
    g_gpu = 0;
    g_fallback = 0;
    g_vertex_count = 0;
    if (begin_gpu()) {
        g_gpu = 1;
        return 1;
    }
    begin_fallback();
    return g_cr ? 2 : 0;
}

void nu_gpu_clear(int rgb) {
    g_rgb = rgb;
    if (g_gpu) {
        gl_clear_color(((rgb >> 16) & 255) / 255.0f, ((rgb >> 8) & 255) / 255.0f,
                       (rgb & 255) / 255.0f, 1.0f);
        gl_clear(GL_COLOR_BUFFER_BIT);
    } else if (g_cr) {
        set_rgb(g_cr, rgb, 255);
        cairo_paint(g_cr);
    }
}

void nu_gpu_rect(int x, int y, int w, int h, int rgb, int alpha, int radius) {
    if (g_fallback) {
        if (!g_cr) return;
        set_rgb(g_cr, rgb, alpha);
        rounded_path(g_cr, x, y, w, h, radius);
        cairo_fill(g_cr);
        return;
    }
    if (!g_gpu) return;
    if (g_shape_count >= MAX_SHAPES) {
        nu_gpu_note_drop(NAXUI_DROP_SHAPES);
        return;
    }
    rect_t clip = current_clip();
    rect_t box = {x, y, w, h};
    rect_t vis = intersect_rect(clip, box);
    if (vis.w <= 0 || vis.h <= 0) return;
    shape_t *s = &g_shapes[g_shape_count++];
    s->is_line = 0;
    if (radius > 0) {
        // Keep the original geometry so flush_shapes can build rounded corner
        // fans; scissor clipping still trims the result.
        s->x = x; s->y = y; s->w = w; s->h = h;
    } else {
        s->x = vis.x; s->y = vis.y; s->w = vis.w; s->h = vis.h;
    }
    s->x2 = 0; s->y2 = 0; s->width = 0;
    s->radius = radius > 0 ? radius : 0;
    s->rgb = rgb; s->alpha = alpha;
    s->clip_x = clip.x; s->clip_y = clip.y; s->clip_w = clip.w; s->clip_h = clip.h;
}

void nu_gpu_line(int x1, int y1, int x2, int y2, int rgb, int alpha, int width) {
    if (g_fallback) {
        if (!g_cr) return;
        set_rgb(g_cr, rgb, alpha);
        cairo_set_line_width(g_cr, width);
        cairo_set_line_cap(g_cr, CAIRO_LINE_CAP_ROUND);
        cairo_move_to(g_cr, x1, y1);
        cairo_line_to(g_cr, x2, y2);
        cairo_stroke(g_cr);
        return;
    }
    if (!g_gpu) return;
    if (g_shape_count >= MAX_SHAPES) {
        nu_gpu_note_drop(NAXUI_DROP_SHAPES);
        return;
    }
    rect_t clip = current_clip();
    shape_t *s = &g_shapes[g_shape_count++];
    s->is_line = 1;
    s->x = x1; s->y = y1; s->x2 = x2; s->y2 = y2; s->width = width < 1 ? 1 : width;
    s->w = 0; s->h = 0;
    s->rgb = rgb; s->alpha = alpha;
    s->clip_x = clip.x; s->clip_y = clip.y; s->clip_w = clip.w; s->clip_h = clip.h;
}

void nu_gpu_stroke(int x, int y, int w, int h, int rgb, int alpha, int radius, int width) {
    if (width < 1) width = 1;
    if (g_fallback) {
        if (!g_cr) return;
        set_rgb(g_cr, rgb, alpha);
        cairo_set_line_width(g_cr, width);
        rounded_path(g_cr, x + width / 2.0, y + width / 2.0,
                     w - width, h - width, radius);
        cairo_stroke(g_cr);
        return;
    }
    double maxr = (w < h ? w : h) / 2.0;
    double r = radius;
    if (r > maxr) r = maxr;
    int ir = (int) r;
    if (ir <= 0) {
        nu_gpu_rect(x, y, w, width, rgb, alpha, 0);
        nu_gpu_rect(x, y + h - width, w, width, rgb, alpha, 0);
        nu_gpu_rect(x, y, width, h, rgb, alpha, 0);
        nu_gpu_rect(x + w - width, y, width, h, rgb, alpha, 0);
        return;
    }
    // Straight edges exclude the corner boxes.
    if (w - 2 * ir > 0) {
        nu_gpu_rect(x + ir, y, w - 2 * ir, width, rgb, alpha, 0);
        nu_gpu_rect(x + ir, y + h - width, w - 2 * ir, width, rgb, alpha, 0);
    }
    if (h - 2 * ir > 0) {
        nu_gpu_rect(x, y + ir, width, h - 2 * ir, rgb, alpha, 0);
        nu_gpu_rect(x + w - width, y + ir, width, h - 2 * ir, rgb, alpha, 0);
    }
    // Approximate each rounded corner with short line segments at the
    // centreline radius, so strokes with radius>0 no longer get square corners.
    double rc = r - width / 2.0;
    if (rc < 0) rc = 0;
    double off = width / 2.0;
    double centers[4][2] = {
        {x + off + rc, y + off + rc},
        {x + w - off - rc, y + off + rc},
        {x + w - off - rc, y + h - off - rc},
        {x + off + rc, y + h - off - rc},
    };
    double starts[4] = {3.141592653589793, 4.71238898038469,
                        0.0, 1.5707963267948966};
    const int seg = 6;
    for (int corner = 0; corner < 4; ++corner) {
        double prev_x = 0, prev_y = 0;
        for (int i = 0; i <= seg; ++i) {
            double a = starts[corner] + (1.5707963267948966 * i) / seg;
            double px = centers[corner][0] + cos(a) * rc;
            double py = centers[corner][1] + sin(a) * rc;
            if (i > 0) {
                nu_gpu_line((int) prev_x, (int) prev_y, (int) px, (int) py,
                            rgb, alpha, width);
            }
            prev_x = px;
            prev_y = py;
        }
    }
}

void nu_gpu_text(int x, int y, const char *text, int size, int bold, int rgb, int alpha) {
    if (!text) return;
    if (g_fallback) {
        if (!g_cr) return;
        ntx_draw_text(g_cr, text, x, y, size, bold, rgb, alpha);
        return;
    }
    if (!g_gpu) return;
    if (g_text_count >= MAX_TEXTS) {
        nu_gpu_note_drop(NAXUI_DROP_TEXTS);
        return;
    }
    rect_t clip = current_clip();
    text_cmd_t *t = &g_texts[g_text_count++];
    t->x = x; t->y = y; t->size = size; t->bold = bold; t->rgb = rgb; t->alpha = alpha;
    t->clip_x = clip.x; t->clip_y = clip.y; t->clip_w = clip.w; t->clip_h = clip.h;
    t->text = strdup(text);
}

int nu_gpu_image(int x, int y, int w, int h, const char *path, int opacity) {
    if (!path || w <= 0 || h <= 0 || opacity <= 0) return 0;
    naxui_image_t decoded;
    if (!naxui_image_decode(path, &decoded)) return 0;
    if (g_fallback) {
        return draw_cairo_image(g_cr, x, y, w, h, path, opacity) ? 1 : 0;
    }
    if (!g_gpu) return 0;
    if (g_image_count >= MAX_IMAGES) {
        nu_gpu_note_drop(NAXUI_DROP_IMAGES);
        return 0;
    }
    rect_t clip = current_clip();
    image_cmd_t *img = &g_images[g_image_count++];
    img->x = x;
    img->y = y;
    img->w = w;
    img->h = h;
    img->opacity = opacity;
    img->clip_x = clip.x;
    img->clip_y = clip.y;
    img->clip_w = clip.w;
    img->clip_h = clip.h;
    img->path = strdup(path);
    return img->path ? 1 : 0;
}

int nu_gpu_svg(int x, int y, int w, int h, const char *commands, int opacity) {
    (void) x;
    (void) y;
    (void) w;
    (void) h;
    (void) commands;
    (void) opacity;
    // The offscreen GPU/Cairo fallback does not implement the SVG command
    // stream; core paints the documented unsupported placeholder.
    return 0;
}

void nu_gpu_push_clip(int x, int y, int w, int h) {
    if (g_fallback) {
        if (g_cr) {
            cairo_save(g_cr);
            cairo_rectangle(g_cr, x, y, w, h);
            cairo_clip(g_cr);
        }
        return;
    }
    if (g_clip_count >= MAX_CLIPS) {
        nu_gpu_note_drop(NAXUI_DROP_CLIPS);
        return;
    }
    rect_t parent = current_clip();
    rect_t local = {x, y, w, h};
    g_clips[g_clip_count++] = intersect_rect(parent, local);
}

void nu_gpu_pop_clip(void) {
    if (g_fallback) {
        if (g_cr) cairo_restore(g_cr);
        return;
    }
    if (g_clip_count > 0) g_clip_count -= 1;
}

// Fill a rounded rectangle as a triangle fan around its center. Straight
// edges between corner arcs are implicit; scissor handles clipping.
static void write_rounded_rect(float *v, int *at, shape_t *s) {
    double x = s->x, y = s->y, w = s->w, h = s->h;
    double r = s->radius;
    double maxr = (w < h ? w : h) / 2.0;
    if (r > maxr) r = maxr;
    if (r <= 0.5) {
        double x1 = x + w, y1 = y + h;
        write_vertex(v, at, x, y, s->rgb, s->alpha);
        write_vertex(v, at, x1, y, s->rgb, s->alpha);
        write_vertex(v, at, x, y1, s->rgb, s->alpha);
        write_vertex(v, at, x1, y, s->rgb, s->alpha);
        write_vertex(v, at, x1, y1, s->rgb, s->alpha);
        write_vertex(v, at, x, y1, s->rgb, s->alpha);
        return;
    }
    const int seg = 6;
    double cx = x + w / 2.0;
    double cy = y + h / 2.0;
    double centers[4][2] = {
        {x + r, y + r},
        {x + w - r, y + r},
        {x + w - r, y + h - r},
        {x + r, y + h - r},
    };
    double starts[4] = {3.141592653589793, 4.71238898038469,
                        0.0, 1.5707963267948966};
    double pts[4 * (seg + 1)][2];
    int count = 0;
    for (int corner = 0; corner < 4; ++corner) {
        for (int i = 0; i <= seg; ++i) {
            double a = starts[corner] + (1.5707963267948966 * i) / seg;
            pts[count][0] = centers[corner][0] + cos(a) * r;
            pts[count][1] = centers[corner][1] + sin(a) * r;
            count += 1;
        }
    }
    for (int i = 0; i < count; ++i) {
        int j = (i + 1) % count;
        write_vertex(v, at, cx, cy, s->rgb, s->alpha);
        write_vertex(v, at, pts[i][0], pts[i][1], s->rgb, s->alpha);
        write_vertex(v, at, pts[j][0], pts[j][1], s->rgb, s->alpha);
    }
}

static void flush_shapes(void) {
    if (!g_gpu || g_shape_count == 0) return;
    int max_verts = g_shape_count * 120 + 6;
    if (g_vertex_count < max_verts) {
        free(g_vertices);
        g_vertices = (float *) malloc(sizeof(float) * 6 * max_verts);
        g_vertex_count = max_verts;
    }
    if (!g_vertices) return;
    gl_enable(GL_SCISSOR_TEST);
    int at = 0;
    gl_bind_buffer(GL_ARRAY_BUFFER, g_vbo);
    for (int i = 0; i < g_shape_count; ++i) {
        shape_t *s = &g_shapes[i];
        int start = at;
        if (s->is_line) {
            double dx = s->x2 - s->x;
            double dy = s->y2 - s->y;
            double length = sqrt(dx * dx + dy * dy);
            if (length < 0.0001) continue;
            double half = (s->width < 1 ? 1 : s->width) / 2.0;
            double nx = -dy / length * half;
            double ny = dx / length * half;
            double x1 = s->x + nx, y1 = s->y + ny;
            double x2 = s->x - nx, y2 = s->y - ny;
            double x3 = s->x2 + nx, y3 = s->y2 + ny;
            double x4 = s->x2 - nx, y4 = s->y2 - ny;
            write_vertex(g_vertices, &at, x1, y1, s->rgb, s->alpha);
            write_vertex(g_vertices, &at, x2, y2, s->rgb, s->alpha);
            write_vertex(g_vertices, &at, x3, y3, s->rgb, s->alpha);
            write_vertex(g_vertices, &at, x2, y2, s->rgb, s->alpha);
            write_vertex(g_vertices, &at, x4, y4, s->rgb, s->alpha);
            write_vertex(g_vertices, &at, x3, y3, s->rgb, s->alpha);
        } else {
            write_rounded_rect(g_vertices, &at, s);
        }
        if (at == start) continue;
        gl_scissor(s->clip_x, g_height - (s->clip_y + s->clip_h), s->clip_w, s->clip_h);
        int verts = at - start;
        gl_buffer_data(GL_ARRAY_BUFFER, (intptr_t) (verts * (int) sizeof(float)),
                       g_vertices + start, GL_STATIC_DRAW);
        gl_draw_arrays(GL_TRIANGLES, 0, verts / 6);
    }
    if (gl_disable) gl_disable(GL_SCISSOR_TEST);
    gl_finish();
}

static void draw_gpu_texts(unsigned char *pixels) {
    if (g_text_count == 0 && g_image_count == 0) return;
    cairo_surface_t *surface = cairo_image_surface_create_for_data(pixels, CAIRO_FORMAT_ARGB32,
                                                                   g_width, g_height, g_width * 4);
    cairo_surface_mark_dirty(surface);
    cairo_t *cr = cairo_create(surface);
    for (int i = 0; i < g_image_count; ++i) {
        image_cmd_t *img = &g_images[i];
        if (!img->path) continue;
        cairo_save(cr);
        cairo_rectangle(cr, img->clip_x, img->clip_y, img->clip_w, img->clip_h);
        cairo_clip(cr);
        draw_cairo_image(cr, img->x, img->y, img->w, img->h, img->path,
                         img->opacity);
        cairo_restore(cr);
    }
    for (int i = 0; i < g_text_count; ++i) {
        text_cmd_t *t = &g_texts[i];
        if (!t->text) continue;
        cairo_save(cr);
        cairo_rectangle(cr, t->clip_x, t->clip_y, t->clip_w, t->clip_h);
        cairo_clip(cr);
        ntx_draw_text(cr, t->text, t->x, t->y, t->size, t->bold, t->rgb, t->alpha);
        cairo_restore(cr);
    }
    cairo_surface_flush(surface);
    cairo_destroy(cr);
    cairo_surface_destroy(surface);
}

static void cleanup_gpu(void) {
    for (int i = 0; i < g_text_count; ++i) {
        free(g_texts[i].text);
        g_texts[i].text = NULL;
    }
    for (int i = 0; i < g_image_count; ++i) {
        free(g_images[i].path);
        g_images[i].path = NULL;
    }
    g_image_count = 0;
    if (g_fbo && gl_delete_framebuffers) {
        gl_delete_framebuffers(1, &g_fbo);
        g_fbo = 0;
    }
    if (g_fbo_texture && gl_delete_textures) {
        gl_delete_textures(1, &g_fbo_texture);
        g_fbo_texture = 0;
    }
    if (g_display) {
        if (egl_make_current) egl_make_current(g_display, NULL, NULL, NULL);
        if (egl_destroy_surface && g_surface) egl_destroy_surface(g_display, g_surface);
        if (egl_destroy_context && g_context) egl_destroy_context(g_display, g_context);
        if (egl_terminate) egl_terminate(g_display);
    }
    g_surface = NULL;
    g_context = NULL;
    g_display = NULL;
    g_gpu = 0;
}

int nu_gpu_end(const char *path) {
    int status = 0;
    if (g_fallback) {
        if (g_cr && g_cairo_surface) {
            cairo_surface_flush(g_cairo_surface);
            status = cairo_surface_write_to_png(g_cairo_surface, path);
        }
        if (g_cr) cairo_destroy(g_cr);
        if (g_cairo_surface) cairo_surface_destroy(g_cairo_surface);
        g_cr = NULL;
        g_cairo_surface = NULL;
        g_fallback = 0;
        return status;
    }
    if (!g_gpu) return 1;
    flush_shapes();
    g_pixels = (unsigned char *) malloc((size_t) g_width * g_height * 4);
    if (g_pixels) {
        gl_read_pixels(0, 0, g_width, g_height, GL_RGBA, GL_UNSIGNED_BYTE, g_pixels);
        // GL gives RGBA; Cairo ARGB32 on little-endian expects BGRA.
        for (int i = 0; i < g_width * g_height; ++i) {
            unsigned char r = g_pixels[i * 4];
            g_pixels[i * 4] = g_pixels[i * 4 + 2];
            g_pixels[i * 4 + 2] = r;
            g_pixels[i * 4 + 3] = 255;
        }
        draw_gpu_texts(g_pixels);
        cairo_surface_t *surface = cairo_image_surface_create_for_data(g_pixels, CAIRO_FORMAT_ARGB32,
                                                                       g_width, g_height, g_width * 4);
        cairo_surface_mark_dirty(surface);
        status = cairo_surface_write_to_png(surface, path);
        cairo_surface_destroy(surface);
        free(g_pixels);
        g_pixels = NULL;
    } else {
        status = 1;
    }
    cleanup_gpu();
    return status;
}

#ifdef NAXUI_TEST_HOOKS
static void nu_gpu_test_free_queue(void) {
    for (int i = 0; i < g_text_count; ++i) {
        free(g_texts[i].text);
        g_texts[i].text = NULL;
    }
    for (int i = 0; i < g_image_count; ++i) {
        free(g_images[i].path);
        g_images[i].path = NULL;
    }
    g_shape_count = 0;
    g_text_count = 0;
    g_image_count = 0;
    g_clip_count = 0;
    g_vertex_count = 0;
}

// Queue-only hooks for the capacity smoke test. They never initialize EGL/GL;
// they select the GPU fixed-capacity queue directly.
void nu_gpu_test_begin_queue(int w, int h) {
    nu_gpu_test_free_queue();
    g_width = w < 1 ? 1 : w;
    g_height = h < 1 ? 1 : h;
    g_gpu = 1;
    g_fallback = 0;
}

void nu_gpu_test_reset_queue(void) {
    nu_gpu_test_free_queue();
}

void nu_gpu_test_end_queue(void) {
    nu_gpu_test_free_queue();
    g_gpu = 0;
}
#endif
