// Windowed OpenGL/GLES2 renderer for the native backend.
//
// shim.c owns the GTK3/X11 window and input; this file draws canvas_t
// primitives through GtkGLArea's context or an EGL surface. Text runs are
// rendered by Pango into cached per-string textures. GL is loaded with dlopen,
// so building needs no development headers.

#define _POSIX_C_SOURCE 200809L

#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>

#include "image.h"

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
#define EGL_WINDOW_BIT 0x0004
#define EGL_RENDERABLE_TYPE 0x3040
#define EGL_OPENGL_ES2_BIT 0x0004
#define EGL_RED_SIZE 0x3024
#define EGL_GREEN_SIZE 0x3025
#define EGL_BLUE_SIZE 0x3026
#define EGL_ALPHA_SIZE 0x3028
#define EGL_CONTEXT_CLIENT_VERSION 0x3098
#define EGL_PLATFORM_X11_KHR 0x31D5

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
#define GL_ONE 1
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

typedef EGLDisplay (*PFN_eglGetDisplay)(void *);
typedef EGLDisplay (*PFN_eglGetPlatformDisplayEXT)(EGLenum, void *, const EGLint *);
typedef void *(*PFN_eglGetProcAddress)(const char *);
typedef int (*PFN_eglInitialize)(EGLDisplay, EGLint *, EGLint *);
typedef int (*PFN_eglChooseConfig)(EGLDisplay, const EGLint *, EGLConfig *, EGLint, EGLint *);
typedef EGLSurface (*PFN_eglCreateWindowSurface)(EGLDisplay, EGLConfig, unsigned long,
                                                 const EGLint *);
typedef EGLContext (*PFN_eglCreateContext)(EGLDisplay, EGLConfig, EGLContext, const EGLint *);
typedef int (*PFN_eglMakeCurrent)(EGLDisplay, EGLSurface, EGLSurface, EGLContext);
typedef int (*PFN_eglSwapBuffers)(EGLDisplay, EGLSurface);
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
typedef GLint (*PFN_glGetUniformLocation)(GLuint, const char *);
typedef void (*PFN_glUniform1i)(GLint, int);
typedef void (*PFN_glUniform1f)(GLint, float);
typedef void (*PFN_glGenBuffers)(int, GLuint *);
typedef void (*PFN_glBindBuffer)(GLenum, GLuint);
typedef void (*PFN_glBufferData)(GLenum, intptr_t, const void *, GLenum);
typedef void (*PFN_glEnableVertexAttribArray)(GLuint);
typedef void (*PFN_glVertexAttribPointer)(GLuint, int, GLenum, unsigned char, int,
                                          const void *);
typedef void (*PFN_glDrawArrays)(GLenum, int, int);
typedef void (*PFN_glScissor)(int, int, int, int);
typedef void (*PFN_glGenTextures)(int, GLuint *);
typedef void (*PFN_glBindTexture)(GLenum, GLuint);
typedef void (*PFN_glTexImage2D)(GLenum, int, int, int, int, int, GLenum, GLenum,
                                 const void *);
typedef void (*PFN_glTexParameteri)(GLenum, GLenum, int);
typedef void (*PFN_glDeleteTextures)(int, const GLuint *);
typedef void (*PFN_glDeleteBuffers)(int, const GLuint *);
typedef void (*PFN_glDeleteProgram)(GLuint);
typedef void (*PFN_glGenVertexArrays)(int, GLuint *);
typedef void (*PFN_glBindVertexArray)(GLuint);
typedef void (*PFN_glDeleteVertexArrays)(int, const GLuint *);
typedef GLenum (*PFN_glGetError)(void);
typedef void (*PFN_glGetShaderInfoLog)(GLuint, int, int *, char *);
typedef void (*PFN_glGetProgramInfoLog)(GLuint, int, int *, char *);
typedef const unsigned char *(*PFN_glGetString)(GLenum);

int ntx_render_text(const char *text, int size, int bold, int rgb, int alpha,
                    unsigned char **pixels, int *out_w, int *out_h);
int ntx_render_text_styled(const char *text, int size, int bold, int italic,
                           int rgb, int alpha, unsigned char **pixels,
                           int *out_w, int *out_h);

#define MAX_SHAPES 8192
#define MAX_TEXTS 4096
#define MAX_CLIPS 64
#define MAX_TEXT_CACHE 256
#define MAX_IMAGES 128
#define MAX_IMAGE_CACHE 32

typedef struct {
    int is_line;
    int x, y, w, h;
    int x2, y2, width;
    int radius;
    int rgb, alpha;
    int clip_x, clip_y, clip_w, clip_h;
} shape_t;

typedef struct {
    int x, y, size, bold, italic, rgb, alpha;
    int clip_x, clip_y, clip_w, clip_h;
    char *text;
} text_cmd_t;

typedef struct {
    int x, y, w, h;
    int opacity;
    int clip_x, clip_y, clip_w, clip_h;
    char *path;
} image_cmd_t;

typedef struct {
    int x, y, w, h;
} rect_t;

typedef struct {
    char *text;
    int size;
    int bold;
    int italic;
    int rgb;
    int alpha;
    int w;
    int h;
    GLuint texture;
} text_cache_t;

typedef struct {
    char path[512];
    int w;
    int h;
    GLuint texture;
} image_cache_t;

static void *g_egl_lib = NULL;
static void *g_gles_lib = NULL;
static PFN_eglGetDisplay egl_get_display;
static PFN_eglGetPlatformDisplayEXT egl_get_platform_display;
static PFN_eglInitialize egl_initialize;
static PFN_eglChooseConfig egl_choose_config;
static PFN_eglCreateWindowSurface egl_create_window_surface;
static PFN_eglCreateContext egl_create_context;
static PFN_eglMakeCurrent egl_make_current;
static PFN_eglSwapBuffers egl_swap_buffers;
static PFN_eglTerminate egl_terminate;
static PFN_eglDestroySurface egl_destroy_surface;
static PFN_eglDestroyContext egl_destroy_context;
static PFN_eglGetError egl_get_error;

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
static PFN_glGetUniformLocation gl_get_uniform_location;
static PFN_glUniform1i gl_uniform1i;
static PFN_glUniform1f gl_uniform1f;
static PFN_glGenBuffers gl_gen_buffers;
static PFN_glBindBuffer gl_bind_buffer;
static PFN_glBufferData gl_buffer_data;
static PFN_glEnableVertexAttribArray gl_enable_attrib;
static PFN_glVertexAttribPointer gl_vertex_attrib;
static PFN_glDrawArrays gl_draw_arrays;
static PFN_glScissor gl_scissor;
static PFN_glGenTextures gl_gen_textures;
static PFN_glBindTexture gl_bind_texture;
static PFN_glTexImage2D gl_tex_image_2d;
static PFN_glTexParameteri gl_tex_parameteri;
static PFN_glDeleteTextures gl_delete_textures;
static PFN_glDeleteBuffers gl_delete_buffers;
static PFN_glDeleteProgram gl_delete_program;
static PFN_glGenVertexArrays gl_gen_vertex_arrays;
static PFN_glBindVertexArray gl_bind_vertex_array;
static PFN_glDeleteVertexArrays gl_delete_vertex_arrays;
static PFN_glGetError gl_get_error;
static PFN_glGetShaderInfoLog gl_get_shader_info_log;
static PFN_glGetProgramInfoLog gl_get_program_info_log;
static PFN_glGetString gl_get_string;

static int g_active = 0;
static int g_external = 0;
static int g_desktop_gl = 0;
static int g_gl_ready = 0;
static int g_width = 0;
static int g_height = 0;
static int g_shape_count = 0;
static int g_text_count = 0;
static int g_image_count = 0;
static int g_clip_count = 0;
static int g_clear_pending = 0;
static int g_clear_rgb = 0xffffff;
static rect_t g_clips[MAX_CLIPS];
static shape_t g_shapes[MAX_SHAPES];
static text_cmd_t g_texts[MAX_TEXTS];
static image_cmd_t g_images[MAX_IMAGES];

static EGLDisplay g_display = NULL;
static EGLSurface g_surface = NULL;
static EGLContext g_context = NULL;

static GLuint g_solid_program = 0;
static GLuint g_solid_vbo = 0;
static GLuint g_solid_vao = 0;
static GLint g_solid_pos = -1;
static GLint g_solid_col = -1;

static GLuint g_text_program = 0;
static GLuint g_text_vbo = 0;
static GLuint g_text_vao = 0;
static GLint g_text_pos = -1;
static GLint g_text_uv = -1;
static GLint g_text_sampler = -1;
static GLint g_text_opacity = -1;
static text_cache_t g_text_cache[MAX_TEXT_CACHE];
static int g_text_cache_count = 0;
static int g_text_cache_next = 0;
static image_cache_t g_image_cache[MAX_IMAGE_CACHE];
static int g_image_cache_count = 0;
static int g_image_cache_next = 0;

static float *g_vertices = NULL;
static int g_vertex_capacity = 0;

static void *load_symbol(void *lib, const char *name) {
    return lib ? dlsym(lib, name) : NULL;
}

static int load_egl(void) {
    if (g_egl_lib) return 1;
    g_egl_lib = dlopen("libEGL.so.1", RTLD_NOW);
    if (!g_egl_lib) return 0;
    egl_get_display = (PFN_eglGetDisplay) load_symbol(g_egl_lib, "eglGetDisplay");
    egl_initialize = (PFN_eglInitialize) load_symbol(g_egl_lib, "eglInitialize");
    egl_choose_config = (PFN_eglChooseConfig) load_symbol(g_egl_lib, "eglChooseConfig");
    egl_create_window_surface =
        (PFN_eglCreateWindowSurface) load_symbol(g_egl_lib, "eglCreateWindowSurface");
    egl_create_context = (PFN_eglCreateContext) load_symbol(g_egl_lib, "eglCreateContext");
    egl_make_current = (PFN_eglMakeCurrent) load_symbol(g_egl_lib, "eglMakeCurrent");
    egl_swap_buffers = (PFN_eglSwapBuffers) load_symbol(g_egl_lib, "eglSwapBuffers");
    egl_terminate = (PFN_eglTerminate) load_symbol(g_egl_lib, "eglTerminate");
    egl_destroy_surface = (PFN_eglDestroySurface) load_symbol(g_egl_lib, "eglDestroySurface");
    egl_destroy_context = (PFN_eglDestroyContext) load_symbol(g_egl_lib, "eglDestroyContext");
    egl_get_error = (PFN_eglGetError) load_symbol(g_egl_lib, "eglGetError");
    PFN_eglGetProcAddress get_proc =
        (PFN_eglGetProcAddress) load_symbol(g_egl_lib, "eglGetProcAddress");
    if (get_proc) {
        egl_get_platform_display =
            (PFN_eglGetPlatformDisplayEXT) get_proc("eglGetPlatformDisplayEXT");
        if (!egl_get_platform_display) {
            egl_get_platform_display =
                (PFN_eglGetPlatformDisplayEXT) load_symbol(g_egl_lib, "eglGetPlatformDisplay");
        }
    }
    return egl_get_display && egl_initialize && egl_choose_config &&
           egl_create_window_surface && egl_create_context && egl_make_current &&
           egl_swap_buffers;
}

static int load_gles(void) {
    if (g_gles_lib) return 1;
    g_gles_lib = dlopen(g_desktop_gl ? "libGL.so.1" : "libGLESv2.so.2",
                        RTLD_NOW | RTLD_GLOBAL);
    if (!g_gles_lib) return 0;
#define LOAD(var, sym) \
    do { *(void **) (&var) = load_symbol(g_gles_lib, sym); if (!var) return 0; } while (0)
    LOAD(gl_viewport, "glViewport");
    LOAD(gl_clear_color, "glClearColor");
    LOAD(gl_clear, "glClear");
    LOAD(gl_enable, "glEnable");
    LOAD(gl_disable, "glDisable");
    LOAD(gl_blend_func, "glBlendFunc");
    LOAD(gl_create_shader, "glCreateShader");
    LOAD(gl_shader_source, "glShaderSource");
    LOAD(gl_compile_shader, "glCompileShader");
    LOAD(gl_get_shaderiv, "glGetShaderiv");
    LOAD(gl_create_program, "glCreateProgram");
    LOAD(gl_attach_shader, "glAttachShader");
    LOAD(gl_link_program, "glLinkProgram");
    LOAD(gl_get_programiv, "glGetProgramiv");
    LOAD(gl_use_program, "glUseProgram");
    LOAD(gl_get_attrib_location, "glGetAttribLocation");
    LOAD(gl_get_uniform_location, "glGetUniformLocation");
    LOAD(gl_uniform1i, "glUniform1i");
    LOAD(gl_uniform1f, "glUniform1f");
    LOAD(gl_gen_buffers, "glGenBuffers");
    LOAD(gl_bind_buffer, "glBindBuffer");
    LOAD(gl_buffer_data, "glBufferData");
    LOAD(gl_enable_attrib, "glEnableVertexAttribArray");
    LOAD(gl_vertex_attrib, "glVertexAttribPointer");
    LOAD(gl_draw_arrays, "glDrawArrays");
    LOAD(gl_scissor, "glScissor");
    LOAD(gl_gen_textures, "glGenTextures");
    LOAD(gl_bind_texture, "glBindTexture");
    LOAD(gl_tex_image_2d, "glTexImage2D");
    LOAD(gl_tex_parameteri, "glTexParameteri");
    LOAD(gl_delete_textures, "glDeleteTextures");
    LOAD(gl_delete_buffers, "glDeleteBuffers");
    LOAD(gl_delete_program, "glDeleteProgram");
    LOAD(gl_get_error, "glGetError");
    LOAD(gl_get_shader_info_log, "glGetShaderInfoLog");
    LOAD(gl_get_program_info_log, "glGetProgramInfoLog");
    LOAD(gl_get_string, "glGetString");
    if (g_desktop_gl) {
        LOAD(gl_gen_vertex_arrays, "glGenVertexArrays");
        LOAD(gl_bind_vertex_array, "glBindVertexArray");
        LOAD(gl_delete_vertex_arrays, "glDeleteVertexArrays");
    }
#undef LOAD
    return gl_viewport && gl_clear_color && gl_clear && gl_enable && gl_disable &&
           gl_blend_func && gl_create_shader && gl_shader_source && gl_compile_shader &&
           gl_create_program && gl_attach_shader && gl_link_program && gl_use_program &&
           gl_get_attrib_location && gl_get_uniform_location && gl_uniform1i &&
           gl_gen_buffers && gl_bind_buffer && gl_buffer_data && gl_enable_attrib &&
           gl_vertex_attrib && gl_draw_arrays && gl_scissor && gl_gen_textures &&
           gl_bind_texture && gl_tex_image_2d && gl_tex_parameteri &&
           gl_uniform1f;
}

static void log_shader_error(GLuint shader, const char *stage) {
    if (!gl_get_shader_info_log) {
        fprintf(stderr, "native: %s shader compilation failed\n", stage);
        return;
    }
    char log[2048];
    int written = 0;
    log[0] = 0;
    gl_get_shader_info_log(shader, (int) sizeof(log) - 1, &written, log);
    log[sizeof(log) - 1] = 0;
    fprintf(stderr, "native: %s shader compilation failed: %s\n",
            stage, log[0] ? log : "(no info log)");
}

static GLuint compile_shader(GLenum type, const char *source, const char *stage) {
    GLuint shader = gl_create_shader(type);
    if (!shader) return 0;
    gl_shader_source(shader, 1, &source, NULL);
    gl_compile_shader(shader);
    int ok = 0;
    if (gl_get_shaderiv) gl_get_shaderiv(shader, 0x8B81, &ok);
    if (!ok) {
        log_shader_error(shader, stage);
        return 0;
    }
    return shader;
}

static void log_program_error(GLuint program) {
    if (!gl_get_program_info_log) {
        fprintf(stderr, "native: shader program link failed\n");
        return;
    }
    char log[2048];
    int written = 0;
    log[0] = 0;
    gl_get_program_info_log(program, (int) sizeof(log) - 1, &written, log);
    log[sizeof(log) - 1] = 0;
    fprintf(stderr, "native: shader program link failed: %s\n",
            log[0] ? log : "(no info log)");
}

static int init_solid_program(void) {
    static const char *vertex_es =
        "#version 100\n"
        "attribute vec2 a_pos; attribute vec4 a_col; varying vec4 v_col;"
        "void main(){v_col=a_col;gl_Position=vec4(a_pos,0.0,1.0);}";
    static const char *fragment_es =
        "#version 100\n"
        "precision mediump float; varying vec4 v_col;"
        "void main(){gl_FragColor=v_col;}";
    static const char *vertex_gl =
        "#version 150\n"
        "in vec2 a_pos; in vec4 a_col; out vec4 v_col;"
        "void main(){v_col=a_col;gl_Position=vec4(a_pos,0.0,1.0);}";
    static const char *fragment_gl =
        "#version 150\n"
        "in vec4 v_col; out vec4 frag_color;"
        "void main(){frag_color=v_col;}";
    static const char *vertex_gl_legacy =
        "attribute vec2 a_pos; attribute vec4 a_col; varying vec4 v_col;"
        "void main(){v_col=a_col;gl_Position=vec4(a_pos,0.0,1.0);}";
    static const char *fragment_gl_legacy =
        "varying vec4 v_col; void main(){gl_FragColor=v_col;}";
    GLuint vs = compile_shader(GL_VERTEX_SHADER,
                               g_desktop_gl ? vertex_gl : vertex_es,
                               g_desktop_gl ? "desktop vertex" : "GLES vertex");
    GLuint fs = compile_shader(GL_FRAGMENT_SHADER,
                               g_desktop_gl ? fragment_gl : fragment_es,
                               g_desktop_gl ? "desktop fragment" : "GLES fragment");
    if (g_desktop_gl && (!vs || !fs)) {
        fprintf(stderr, "native: retrying solid shaders with GLSL 1.20 compatibility\n");
        vs = compile_shader(GL_VERTEX_SHADER, vertex_gl_legacy, "desktop vertex legacy");
        fs = compile_shader(GL_FRAGMENT_SHADER, fragment_gl_legacy,
                            "desktop fragment legacy");
    }
    if (!vs || !fs) return 0;
    g_solid_program = gl_create_program();
    gl_attach_shader(g_solid_program, vs);
    gl_attach_shader(g_solid_program, fs);
    gl_link_program(g_solid_program);
    int ok = 0;
    if (gl_get_programiv) gl_get_programiv(g_solid_program, 0x8B82, &ok);
    if (!ok) {
        log_program_error(g_solid_program);
        return 0;
    }
    gl_use_program(g_solid_program);
    if (g_desktop_gl && gl_bind_vertex_array && g_solid_vao) {
        gl_bind_vertex_array(g_solid_vao);
    }
    g_solid_pos = gl_get_attrib_location(g_solid_program, "a_pos");
    g_solid_col = gl_get_attrib_location(g_solid_program, "a_col");
    if (g_solid_pos < 0 || g_solid_col < 0) return 0;
    gl_gen_buffers(1, &g_solid_vbo);
    if (!g_solid_vbo) return 0;
    gl_bind_buffer(GL_ARRAY_BUFFER, g_solid_vbo);
    gl_enable_attrib(g_solid_pos);
    gl_vertex_attrib(g_solid_pos, 2, GL_FLOAT, GL_FALSE, 6 * (int) sizeof(float),
                     (void *) 0);
    gl_enable_attrib(g_solid_col);
    gl_vertex_attrib(g_solid_col, 4, GL_FLOAT, GL_FALSE, 6 * (int) sizeof(float),
                     (void *) (2 * sizeof(float)));
    return 1;
}

static int init_text_program(void) {
    static const char *vertex_es =
        "#version 100\n"
        "attribute vec2 a_pos; attribute vec2 a_uv; varying vec2 v_uv;"
        "void main(){v_uv=a_uv;gl_Position=vec4(a_pos,0.0,1.0);}";
    static const char *fragment_es =
        "#version 100\n"
        "precision mediump float; varying vec2 v_uv; uniform sampler2D u_tex;"
        "uniform float u_opacity;"
        "void main(){gl_FragColor=texture2D(u_tex,v_uv)*u_opacity;}";
    static const char *vertex_gl =
        "#version 150\n"
        "in vec2 a_pos; in vec2 a_uv; out vec2 v_uv;"
        "void main(){v_uv=a_uv;gl_Position=vec4(a_pos,0.0,1.0);}";
    static const char *fragment_gl =
        "#version 150\n"
        "in vec2 v_uv; out vec4 frag_color; uniform sampler2D u_tex;"
        "uniform float u_opacity;"
        "void main(){frag_color=texture(u_tex,v_uv)*u_opacity;}";
    static const char *vertex_gl_legacy =
        "attribute vec2 a_pos; attribute vec2 a_uv; varying vec2 v_uv;"
        "void main(){v_uv=a_uv;gl_Position=vec4(a_pos,0.0,1.0);}";
    static const char *fragment_gl_legacy =
        "varying vec2 v_uv; uniform sampler2D u_tex; uniform float u_opacity;"
        "void main(){gl_FragColor=texture2D(u_tex,v_uv)*u_opacity;}";
    GLuint vs = compile_shader(GL_VERTEX_SHADER,
                               g_desktop_gl ? vertex_gl : vertex_es,
                               g_desktop_gl ? "desktop text vertex" : "GLES text vertex");
    GLuint fs = compile_shader(GL_FRAGMENT_SHADER,
                               g_desktop_gl ? fragment_gl : fragment_es,
                               g_desktop_gl ? "desktop text fragment" : "GLES text fragment");
    if (g_desktop_gl && (!vs || !fs)) {
        fprintf(stderr, "native: retrying text shaders with GLSL 1.20 compatibility\n");
        vs = compile_shader(GL_VERTEX_SHADER, vertex_gl_legacy,
                            "desktop text vertex legacy");
        fs = compile_shader(GL_FRAGMENT_SHADER, fragment_gl_legacy,
                            "desktop text fragment legacy");
    }
    if (!vs || !fs) return 0;
    g_text_program = gl_create_program();
    gl_attach_shader(g_text_program, vs);
    gl_attach_shader(g_text_program, fs);
    gl_link_program(g_text_program);
    int ok = 0;
    if (gl_get_programiv) gl_get_programiv(g_text_program, 0x8B82, &ok);
    if (!ok) {
        log_program_error(g_text_program);
        return 0;
    }
    gl_use_program(g_text_program);
    if (g_desktop_gl && gl_bind_vertex_array && g_text_vao) {
        gl_bind_vertex_array(g_text_vao);
    }
    g_text_pos = gl_get_attrib_location(g_text_program, "a_pos");
    g_text_uv = gl_get_attrib_location(g_text_program, "a_uv");
    g_text_sampler = gl_get_uniform_location(g_text_program, "u_tex");
    g_text_opacity = gl_get_uniform_location(g_text_program, "u_opacity");
    if (g_text_pos < 0 || g_text_uv < 0 || g_text_sampler < 0 ||
        g_text_opacity < 0) {
        return 0;
    }
    gl_gen_buffers(1, &g_text_vbo);
    if (!g_text_vbo) return 0;
    gl_bind_buffer(GL_ARRAY_BUFFER, g_text_vbo);
    gl_enable_attrib(g_text_pos);
    gl_vertex_attrib(g_text_pos, 2, GL_FLOAT, GL_FALSE, 4 * (int) sizeof(float),
                     (void *) 0);
    gl_enable_attrib(g_text_uv);
    gl_vertex_attrib(g_text_uv, 2, GL_FLOAT, GL_FALSE, 4 * (int) sizeof(float),
                     (void *) (2 * sizeof(float)));
    return 1;
}

static void release_gl(void) {
    if (g_text_count > 0) {
        for (int i = 0; i < g_text_count; ++i) {
            free(g_texts[i].text);
            g_texts[i].text = NULL;
        }
        g_text_count = 0;
    }
    if (g_image_count > 0) {
        for (int i = 0; i < g_image_count; ++i) {
            free(g_images[i].path);
            g_images[i].path = NULL;
        }
        g_image_count = 0;
    }
    if (g_display) {
        if (egl_make_current) egl_make_current(g_display, NULL, NULL, NULL);
        if (g_surface && egl_destroy_surface) egl_destroy_surface(g_display, g_surface);
        if (g_context && egl_destroy_context) egl_destroy_context(g_display, g_context);
        if (egl_terminate) egl_terminate(g_display);
    }
    g_display = NULL;
    g_surface = NULL;
    g_context = NULL;
    g_active = 0;
}

static int open_display(void *native_display) {
    EGLDisplay display = NULL;
    if (egl_get_display) display = egl_get_display(native_display);
    EGLint major = 0, minor = 0;
    if (display && egl_initialize(display, &major, &minor)) {
        g_display = display;
        return 1;
    }
    if (egl_get_platform_display) {
        display = egl_get_platform_display(EGL_PLATFORM_X11_KHR, native_display, NULL);
        if (display && egl_initialize(display, &major, &minor)) {
            g_display = display;
            return 1;
        }
    }
    if (egl_get_error) {
        fprintf(stderr, "native: EGL init failed (0x%x)\n", egl_get_error());
    }
    return 0;
}

int ng_open(void *display, unsigned long window, int w, int h) {
    if (g_active) return 1;
    g_width = w;
    g_height = h;
    g_shape_count = 0;
    g_text_count = 0;
    g_image_count = 0;
    g_clip_count = 0;
    g_clear_pending = 0;
    g_vertex_capacity = 0;
    if (!load_egl()) {
        fprintf(stderr, "native: cannot load libEGL.so.1\n");
        return 0;
    }
    if (!load_gles()) {
        fprintf(stderr, "native: cannot load libGLESv2.so.2\n");
        return 0;
    }
    if (!open_display(display)) return 0;

    EGLint config_attrs[] = {
        EGL_SURFACE_TYPE, EGL_WINDOW_BIT,
        EGL_RENDERABLE_TYPE, EGL_OPENGL_ES2_BIT,
        EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_ALPHA_SIZE, 8,
        EGL_NONE
    };
    EGLConfig config = NULL;
    EGLint count = 0;
    if (!egl_choose_config(g_display, config_attrs, &config, 1, &count) || count < 1) {
        fprintf(stderr, "native: EGL config unavailable\n");
        release_gl();
        return 0;
    }
    g_surface = egl_create_window_surface(g_display, config, window, NULL);
    if (!g_surface) {
        if (egl_get_error) {
            fprintf(stderr, "native: EGL window surface failed (0x%x)\n", egl_get_error());
        }
        release_gl();
        return 0;
    }
    EGLint context_attrs[] = {EGL_CONTEXT_CLIENT_VERSION, 2, EGL_NONE};
    g_context = egl_create_context(g_display, config, NULL, context_attrs);
    if (!g_context || !egl_make_current(g_display, g_surface, g_surface, g_context)) {
        fprintf(stderr, "native: EGL context failed (0x%x)\n",
                egl_get_error ? egl_get_error() : 0);
        release_gl();
        return 0;
    }
    if (!init_solid_program() || !init_text_program()) {
        fprintf(stderr, "native: GLES2 shader setup failed\n");
        release_gl();
        return 0;
    }
    gl_viewport(0, 0, w, h);
    gl_enable(GL_BLEND);
    gl_blend_func(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA);
    g_active = 1;
    return 1;
}

// Attach to a GL context owned by the host (GtkGLArea). The caller must make
// the context current before the first ng_present() call.
int ng_open_external(int w, int h, int desktop_gl) {
    if (g_active) return 1;
    g_external = 1;
    g_desktop_gl = desktop_gl ? 1 : 0;
    g_gl_ready = 0;
    g_width = w;
    g_height = h;
    g_shape_count = 0;
    g_text_count = 0;
    g_image_count = 0;
    g_clip_count = 0;
    g_clear_pending = 0;
    g_vertex_capacity = 0;
    if (!load_gles()) {
        fprintf(stderr, "native: cannot load %s\n",
                g_desktop_gl ? "libGL.so.1" : "libGLESv2.so.2");
        return 0;
    }
    g_active = 1;
    return 1;
}

void ng_resize(int w, int h) {
    if (w < 1 || h < 1) return;
    g_width = w;
    g_height = h;
}

static int init_external_gl(void) {
    if (g_gl_ready) return 1;
    if (getenv("NAXUI_GL_DEBUG")) {
        const unsigned char *vendor = gl_get_string ? gl_get_string(0x1F00) : NULL;
        const unsigned char *renderer = gl_get_string ? gl_get_string(0x1F01) : NULL;
        const unsigned char *version = gl_get_string ? gl_get_string(0x1F02) : NULL;
        const unsigned char *sl = gl_get_string ? gl_get_string(0x8B8C) : NULL;
        fprintf(stderr, "native: GL_VENDOR=%s\n",
                vendor ? (const char *) vendor : "?");
        fprintf(stderr, "native: GL_RENDERER=%s\n",
                renderer ? (const char *) renderer : "?");
        fprintf(stderr, "native: GL_VERSION=%s GLSL=%s\n",
                version ? (const char *) version : "?",
                sl ? (const char *) sl : "?");
    }
    gl_viewport(0, 0, g_width, g_height);
    gl_enable(GL_BLEND);
    gl_blend_func(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA);
    if (g_desktop_gl && gl_gen_vertex_arrays) {
        gl_gen_vertex_arrays(1, &g_solid_vao);
        gl_gen_vertex_arrays(1, &g_text_vao);
    }
    if (!init_solid_program() || !init_text_program()) {
        fprintf(stderr, "native: GTK GL shader setup failed\n");
        return 0;
    }
    g_gl_ready = 1;
    return 1;
}

int ng_active(void) {
    return g_active;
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

static void write_vertex(float *v, int *at, double x, double y, int rgb, int alpha) {
    v[*at + 0] = (float) (2.0 * x / g_width - 1.0);
    v[*at + 1] = (float) (1.0 - 2.0 * y / g_height);
    v[*at + 2] = ((rgb >> 16) & 255) / 255.0f;
    v[*at + 3] = ((rgb >> 8) & 255) / 255.0f;
    v[*at + 4] = (rgb & 255) / 255.0f;
    v[*at + 5] = alpha / 255.0f;
    *at += 6;
}

static void flush_shapes(void) {
    if (!g_active || g_shape_count == 0) return;
    int max_verts = g_shape_count * 128 + 6;
    if (g_vertex_capacity < max_verts) {
        free(g_vertices);
        g_vertices = (float *) malloc(sizeof(float) * 6 * max_verts);
        g_vertex_capacity = g_vertices ? max_verts : 0;
    }
    if (!g_vertices) return;
    gl_use_program(g_solid_program);
    if (g_desktop_gl && gl_bind_vertex_array) gl_bind_vertex_array(g_solid_vao);
    gl_bind_buffer(GL_ARRAY_BUFFER, g_solid_vbo);
    gl_enable_attrib(g_solid_pos);
    gl_vertex_attrib(g_solid_pos, 2, GL_FLOAT, GL_FALSE, 6 * (int) sizeof(float),
                     (void *) 0);
    gl_enable_attrib(g_solid_col);
    gl_vertex_attrib(g_solid_col, 4, GL_FLOAT, GL_FALSE, 6 * (int) sizeof(float),
                     (void *) (2 * sizeof(float)));
    gl_enable(GL_SCISSOR_TEST);
    int at = 0;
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
            double x = s->x, y = s->y, w = s->w, h = s->h;
            double r = s->radius;
            double maxr = (w < h ? w : h) / 2.0;
            if (r > maxr) r = maxr;
            if (r <= 0.5) {
                double x1 = x + w, y1 = y + h;
                write_vertex(g_vertices, &at, x, y, s->rgb, s->alpha);
                write_vertex(g_vertices, &at, x1, y, s->rgb, s->alpha);
                write_vertex(g_vertices, &at, x, y1, s->rgb, s->alpha);
                write_vertex(g_vertices, &at, x1, y, s->rgb, s->alpha);
                write_vertex(g_vertices, &at, x1, y1, s->rgb, s->alpha);
                write_vertex(g_vertices, &at, x, y1, s->rgb, s->alpha);
            } else {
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
                    for (int j = 0; j <= seg; ++j) {
                        double a = starts[corner] + (1.5707963267948966 * j) / seg;
                        pts[count][0] = centers[corner][0] + cos(a) * r;
                        pts[count][1] = centers[corner][1] + sin(a) * r;
                        count += 1;
                    }
                }
                for (int j = 0; j < count; ++j) {
                    int k = (j + 1) % count;
                    write_vertex(g_vertices, &at, cx, cy, s->rgb, s->alpha);
                    write_vertex(g_vertices, &at, pts[j][0], pts[j][1], s->rgb, s->alpha);
                    write_vertex(g_vertices, &at, pts[k][0], pts[k][1], s->rgb, s->alpha);
                }
            }
        }
        if (at == start) continue;
        gl_scissor(s->clip_x, g_height - (s->clip_y + s->clip_h),
                   s->clip_w, s->clip_h);
        int verts = at - start;
        gl_buffer_data(GL_ARRAY_BUFFER, (intptr_t) (verts * (int) sizeof(float)),
                       g_vertices + start, GL_STATIC_DRAW);
        gl_draw_arrays(GL_TRIANGLES, 0, verts / 6);
    }
    gl_disable(GL_SCISSOR_TEST);
}

static void evict_text_cache(text_cache_t *entry) {
    if (entry->texture && gl_delete_textures) {
        gl_delete_textures(1, &entry->texture);
    }
    free(entry->text);
    memset(entry, 0, sizeof(*entry));
}

static void evict_image_cache(image_cache_t *entry) {
    if (entry->texture && gl_delete_textures) {
        gl_delete_textures(1, &entry->texture);
    }
    memset(entry, 0, sizeof(*entry));
}

static image_cache_t *find_image_texture(const char *path) {
    for (int i = 0; i < g_image_cache_count; ++i) {
        if (g_image_cache[i].texture && strcmp(g_image_cache[i].path, path) == 0) {
            return &g_image_cache[i];
        }
    }
    naxui_image_t decoded;
    if (!naxui_image_decode(path, &decoded)) return NULL;
    int slot = 0;
    int added = 0;
    if (g_image_cache_count < MAX_IMAGE_CACHE) {
        slot = g_image_cache_count++;
        added = 1;
    } else {
        slot = g_image_cache_next;
        g_image_cache_next = (g_image_cache_next + 1) % MAX_IMAGE_CACHE;
        evict_image_cache(&g_image_cache[slot]);
    }
    size_t count = (size_t) decoded.width * (size_t) decoded.height;
    unsigned char *premultiplied = (unsigned char *) malloc(count * 4U);
    if (!premultiplied) {
        if (added) g_image_cache_count -= 1;
        return NULL;
    }
    for (size_t i = 0; i < count; ++i) {
        unsigned int a = decoded.rgba[i * 4 + 3];
        premultiplied[i * 4 + 0] =
            (unsigned char) ((unsigned int) decoded.rgba[i * 4 + 0] * a / 255U);
        premultiplied[i * 4 + 1] =
            (unsigned char) ((unsigned int) decoded.rgba[i * 4 + 1] * a / 255U);
        premultiplied[i * 4 + 2] =
            (unsigned char) ((unsigned int) decoded.rgba[i * 4 + 2] * a / 255U);
        premultiplied[i * 4 + 3] = (unsigned char) a;
    }
    GLuint texture = 0;
    gl_gen_textures(1, &texture);
    if (!texture) {
        free(premultiplied);
        if (added) g_image_cache_count -= 1;
        return NULL;
    }
    gl_bind_texture(GL_TEXTURE_2D, texture);
    gl_tex_parameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    gl_tex_parameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    gl_tex_parameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    gl_tex_parameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    gl_tex_image_2d(GL_TEXTURE_2D, 0, GL_RGBA, decoded.width, decoded.height, 0,
                    GL_RGBA, GL_UNSIGNED_BYTE, premultiplied);
    free(premultiplied);
    image_cache_t *entry = &g_image_cache[slot];
    snprintf(entry->path, sizeof(entry->path), "%s", path);
    entry->w = decoded.width;
    entry->h = decoded.height;
    entry->texture = texture;
    return entry;
}

static text_cache_t *find_text_texture(text_cmd_t *cmd) {
    for (int i = 0; i < g_text_cache_count; ++i) {
        text_cache_t *c = &g_text_cache[i];
        if (c->size == cmd->size && c->bold == cmd->bold &&
            c->italic == cmd->italic && c->rgb == cmd->rgb &&
            c->alpha == cmd->alpha && c->text && strcmp(c->text, cmd->text) == 0) {
            return c;
        }
    }
    int slot = 0;
    int added = 0;
    if (g_text_cache_count < MAX_TEXT_CACHE) {
        slot = g_text_cache_count++;
        added = 1;
    } else {
        slot = g_text_cache_next;
        g_text_cache_next = (g_text_cache_next + 1) % MAX_TEXT_CACHE;
        evict_text_cache(&g_text_cache[slot]);
    }
    unsigned char *pixels = NULL;
    int width = 0;
    int height = 0;
    if (!ntx_render_text_styled(cmd->text, cmd->size, cmd->bold, cmd->italic,
                                cmd->rgb, cmd->alpha, &pixels, &width, &height)) {
        if (added) g_text_cache_count -= 1;
        return NULL;
    }
    GLuint texture = 0;
    gl_gen_textures(1, &texture);
    if (!texture) {
        free(pixels);
        if (added) g_text_cache_count -= 1;
        return NULL;
    }
    gl_bind_texture(GL_TEXTURE_2D, texture);
    gl_tex_parameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    gl_tex_parameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    gl_tex_parameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    gl_tex_parameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    gl_tex_image_2d(GL_TEXTURE_2D, 0, GL_RGBA, width, height, 0,
                    GL_RGBA, GL_UNSIGNED_BYTE, pixels);
    free(pixels);
    text_cache_t *entry = &g_text_cache[slot];
    entry->text = strdup(cmd->text);
    entry->size = cmd->size;
    entry->bold = cmd->bold;
    entry->italic = cmd->italic;
    entry->rgb = cmd->rgb;
    entry->alpha = cmd->alpha;
    entry->w = width;
    entry->h = height;
    entry->texture = texture;
    return entry;
}

static void draw_text_overlay(void) {
    if (!g_active || g_text_count == 0) return;
    gl_use_program(g_text_program);
    if (g_desktop_gl && gl_bind_vertex_array) gl_bind_vertex_array(g_text_vao);
    gl_uniform1i(g_text_sampler, 0);
    gl_uniform1f(g_text_opacity, 1.0f);
    gl_bind_buffer(GL_ARRAY_BUFFER, g_text_vbo);
    gl_enable_attrib(g_text_pos);
    gl_vertex_attrib(g_text_pos, 2, GL_FLOAT, GL_FALSE, 4 * (int) sizeof(float),
                     (void *) 0);
    gl_enable_attrib(g_text_uv);
    gl_vertex_attrib(g_text_uv, 2, GL_FLOAT, GL_FALSE, 4 * (int) sizeof(float),
                     (void *) (2 * sizeof(float)));
    gl_blend_func(GL_ONE, GL_ONE_MINUS_SRC_ALPHA);
    gl_enable(GL_SCISSOR_TEST);
    for (int i = 0; i < g_text_count; ++i) {
        text_cmd_t *t = &g_texts[i];
        if (!t->text || t->clip_w <= 0 || t->clip_h <= 0) continue;
        text_cache_t *cached = find_text_texture(t);
        if (!cached) continue;
        double x0 = t->x - 2;
        double y0 = t->y - 2;
        double x1 = x0 + cached->w;
        double y1 = y0 + cached->h;
        float quad[] = {
            (float) (2.0 * x0 / g_width - 1.0), (float) (1.0 - 2.0 * y0 / g_height),
            0.0f, 0.0f,
            (float) (2.0 * x1 / g_width - 1.0), (float) (1.0 - 2.0 * y0 / g_height),
            1.0f, 0.0f,
            (float) (2.0 * x0 / g_width - 1.0), (float) (1.0 - 2.0 * y1 / g_height),
            0.0f, 1.0f,
            (float) (2.0 * x1 / g_width - 1.0), (float) (1.0 - 2.0 * y0 / g_height),
            1.0f, 0.0f,
            (float) (2.0 * x1 / g_width - 1.0), (float) (1.0 - 2.0 * y1 / g_height),
            1.0f, 1.0f,
            (float) (2.0 * x0 / g_width - 1.0), (float) (1.0 - 2.0 * y1 / g_height),
            0.0f, 1.0f,
        };
        gl_scissor(t->clip_x, g_height - (t->clip_y + t->clip_h),
                   t->clip_w, t->clip_h);
        gl_bind_texture(GL_TEXTURE_2D, cached->texture);
        gl_buffer_data(GL_ARRAY_BUFFER, (intptr_t) sizeof(quad), quad, GL_STATIC_DRAW);
        gl_draw_arrays(GL_TRIANGLES, 0, 6);
    }
    gl_disable(GL_SCISSOR_TEST);
    gl_blend_func(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA);
}

static void draw_image_overlay(void) {
    if (!g_active || g_image_count == 0) return;
    gl_use_program(g_text_program);
    if (g_desktop_gl && gl_bind_vertex_array) gl_bind_vertex_array(g_text_vao);
    gl_uniform1i(g_text_sampler, 0);
    gl_bind_buffer(GL_ARRAY_BUFFER, g_text_vbo);
    gl_enable_attrib(g_text_pos);
    gl_vertex_attrib(g_text_pos, 2, GL_FLOAT, GL_FALSE, 4 * (int) sizeof(float),
                     (void *) 0);
    gl_enable_attrib(g_text_uv);
    gl_vertex_attrib(g_text_uv, 2, GL_FLOAT, GL_FALSE, 4 * (int) sizeof(float),
                     (void *) (2 * sizeof(float)));
    gl_blend_func(GL_ONE, GL_ONE_MINUS_SRC_ALPHA);
    gl_enable(GL_SCISSOR_TEST);
    for (int i = 0; i < g_image_count; ++i) {
        image_cmd_t *img = &g_images[i];
        if (!img->path || img->clip_w <= 0 || img->clip_h <= 0) continue;
        image_cache_t *cached = find_image_texture(img->path);
        if (!cached) continue;
        double x0 = img->x;
        double y0 = img->y;
        double x1 = x0 + img->w;
        double y1 = y0 + img->h;
        float quad[] = {
            (float) (2.0 * x0 / g_width - 1.0), (float) (1.0 - 2.0 * y0 / g_height),
            0.0f, 0.0f,
            (float) (2.0 * x1 / g_width - 1.0), (float) (1.0 - 2.0 * y0 / g_height),
            1.0f, 0.0f,
            (float) (2.0 * x0 / g_width - 1.0), (float) (1.0 - 2.0 * y1 / g_height),
            0.0f, 1.0f,
            (float) (2.0 * x1 / g_width - 1.0), (float) (1.0 - 2.0 * y0 / g_height),
            1.0f, 0.0f,
            (float) (2.0 * x1 / g_width - 1.0), (float) (1.0 - 2.0 * y1 / g_height),
            1.0f, 1.0f,
            (float) (2.0 * x0 / g_width - 1.0), (float) (1.0 - 2.0 * y1 / g_height),
            0.0f, 1.0f,
        };
        gl_uniform1f(g_text_opacity, img->opacity / 255.0f);
        gl_scissor(img->clip_x, g_height - (img->clip_y + img->clip_h),
                   img->clip_w, img->clip_h);
        gl_bind_texture(GL_TEXTURE_2D, cached->texture);
        gl_buffer_data(GL_ARRAY_BUFFER, (intptr_t) sizeof(quad), quad, GL_STATIC_DRAW);
        gl_draw_arrays(GL_TRIANGLES, 0, 6);
    }
    gl_disable(GL_SCISSOR_TEST);
    gl_blend_func(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA);
}

void ng_clear(int rgb) {
    if (!g_active) return;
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
    if (g_external) {
        g_clear_pending = 1;
        g_clear_rgb = rgb;
        return;
    }
    gl_clear_color(((rgb >> 16) & 255) / 255.0f, ((rgb >> 8) & 255) / 255.0f,
                   (rgb & 255) / 255.0f, 1.0f);
    gl_clear(GL_COLOR_BUFFER_BIT);
}

void ng_rect(int x, int y, int w, int h, int rgb, int alpha, int radius) {
    if (!g_active || g_shape_count >= MAX_SHAPES) return;
    rect_t clip = current_clip();
    if (radius <= 0) {
        rect_t box = {x, y, w, h};
        rect_t vis = intersect_rect(clip, box);
        if (vis.w <= 0 || vis.h <= 0) return;
        x = vis.x;
        y = vis.y;
        w = vis.w;
        h = vis.h;
    }
    shape_t *s = &g_shapes[g_shape_count++];
    s->is_line = 0;
    s->x = x; s->y = y; s->w = w; s->h = h;
    s->x2 = 0; s->y2 = 0; s->width = 0;
    s->radius = radius > 0 ? radius : 0;
    s->rgb = rgb;
    s->alpha = alpha;
    s->clip_x = clip.x;
    s->clip_y = clip.y;
    s->clip_w = clip.w;
    s->clip_h = clip.h;
}

void ng_line(int x1, int y1, int x2, int y2, int rgb, int alpha, int width) {
    if (!g_active || g_shape_count >= MAX_SHAPES) return;
    rect_t clip = current_clip();
    shape_t *s = &g_shapes[g_shape_count++];
    s->is_line = 1;
    s->x = x1; s->y = y1; s->x2 = x2; s->y2 = y2;
    s->w = 0; s->h = 0;
    s->width = width < 1 ? 1 : width;
    s->radius = 0;
    s->rgb = rgb;
    s->alpha = alpha;
    s->clip_x = clip.x;
    s->clip_y = clip.y;
    s->clip_w = clip.w;
    s->clip_h = clip.h;
}

void ng_stroke(int x, int y, int w, int h, int rgb, int alpha, int radius, int width) {
    if (!g_active) return;
    if (width < 1) width = 1;
    double maxr = (w < h ? w : h) / 2.0;
    double r = radius;
    if (r > maxr) r = maxr;
    int ir = (int) r;
    if (ir <= 0) {
        ng_rect(x, y, w, width, rgb, alpha, 0);
        ng_rect(x, y + h - width, w, width, rgb, alpha, 0);
        ng_rect(x, y, width, h, rgb, alpha, 0);
        ng_rect(x + w - width, y, width, h, rgb, alpha, 0);
        return;
    }
    if (w - 2 * ir > 0) {
        ng_rect(x + ir, y, w - 2 * ir, width, rgb, alpha, 0);
        ng_rect(x + ir, y + h - width, w - 2 * ir, width, rgb, alpha, 0);
    }
    if (h - 2 * ir > 0) {
        ng_rect(x, y + ir, width, h - 2 * ir, rgb, alpha, 0);
        ng_rect(x + w - width, y + ir, width, h - 2 * ir, rgb, alpha, 0);
    }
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
                ng_line((int) prev_x, (int) prev_y, (int) px, (int) py,
                        rgb, alpha, width);
            }
            prev_x = px;
            prev_y = py;
        }
    }
}

int ng_text_styled(int x, int y, const char *text, int size, int bold,
                   int italic, int rgb, int alpha) {
    if (!g_active || !text || g_text_count >= MAX_TEXTS) return 0;
    rect_t clip = current_clip();
    text_cmd_t *t = &g_texts[g_text_count++];
    t->x = x; t->y = y;
    t->size = size;
    t->bold = bold;
    t->italic = italic;
    t->rgb = rgb;
    t->alpha = alpha;
    t->clip_x = clip.x;
    t->clip_y = clip.y;
    t->clip_w = clip.w;
    t->clip_h = clip.h;
    t->text = strdup(text);
    return 1;
}

void ng_text(int x, int y, const char *text, int size, int bold, int rgb, int alpha) {
    (void) ng_text_styled(x, y, text, size, bold, 0, rgb, alpha);
}

int ng_image(int x, int y, int w, int h, const char *path, int opacity) {
    naxui_image_t decoded;
    if (!g_active || !path || w <= 0 || h <= 0 || opacity <= 0 ||
        g_image_count >= MAX_IMAGES) {
        return 0;
    }
    if (!naxui_image_decode(path, &decoded)) return 0;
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

void ng_push_clip(int x, int y, int w, int h) {
    if (!g_active || g_clip_count >= MAX_CLIPS) return;
    rect_t parent = current_clip();
    rect_t local = {x, y, w, h};
    g_clips[g_clip_count++] = intersect_rect(parent, local);
}

void ng_pop_clip(void) {
    if (g_clip_count > 0) g_clip_count -= 1;
}

void ng_flush_text(void) {
    // Draw the primitives queued before this point into the current frame.
    // Overlay painting uses this before painting popup backgrounds so earlier
    // text cannot be layered above the popup at present time.
    if (!g_active) return;
    if (g_external && !init_external_gl()) return;
    if (g_external) {
        gl_viewport(0, 0, g_width, g_height);
        if (g_clear_pending) {
            gl_clear_color(((g_clear_rgb >> 16) & 255) / 255.0f,
                           ((g_clear_rgb >> 8) & 255) / 255.0f,
                           (g_clear_rgb & 255) / 255.0f, 1.0f);
            gl_clear(GL_COLOR_BUFFER_BIT);
            g_clear_pending = 0;
        }
    }
    flush_shapes();
    draw_image_overlay();
    draw_text_overlay();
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
}

void ng_present(void) {
    if (!g_active) return;
    if (g_external && !init_external_gl()) {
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
        return;
    }
    if (g_external) {
        // gtk_draw_cb makes the GtkGLArea context current before calling
        // ng_present; syncing the viewport here keeps resize and expose
        // rendering aligned even if nu_resize ran outside a GL callback.
        gl_viewport(0, 0, g_width, g_height);
    }
    if (g_external && g_clear_pending) {
        gl_clear_color(((g_clear_rgb >> 16) & 255) / 255.0f,
                       ((g_clear_rgb >> 8) & 255) / 255.0f,
                       (g_clear_rgb & 255) / 255.0f, 1.0f);
        gl_clear(GL_COLOR_BUFFER_BIT);
    }
    flush_shapes();
    draw_image_overlay();
    draw_text_overlay();
    if (!g_external) egl_swap_buffers(g_display, g_surface);
}

void ng_close(void) {
    if (!g_active) return;
    if (g_text_count > 0) {
        for (int i = 0; i < g_text_count; ++i) {
            free(g_texts[i].text);
            g_texts[i].text = NULL;
        }
    }
    if (g_image_count > 0) {
        for (int i = 0; i < g_image_count; ++i) {
            free(g_images[i].path);
            g_images[i].path = NULL;
        }
        g_image_count = 0;
    }
    if (g_solid_vbo && gl_delete_buffers) gl_delete_buffers(1, &g_solid_vbo);
    if (g_text_vbo && gl_delete_buffers) gl_delete_buffers(1, &g_text_vbo);
    if (g_solid_vao && gl_delete_vertex_arrays) gl_delete_vertex_arrays(1, &g_solid_vao);
    if (g_text_vao && gl_delete_vertex_arrays) gl_delete_vertex_arrays(1, &g_text_vao);
    for (int i = 0; i < g_text_cache_count; ++i) {
        evict_text_cache(&g_text_cache[i]);
    }
    g_text_cache_count = 0;
    g_text_cache_next = 0;
    for (int i = 0; i < g_image_cache_count; ++i) {
        evict_image_cache(&g_image_cache[i]);
    }
    g_image_cache_count = 0;
    g_image_cache_next = 0;
    if (g_solid_program && gl_delete_program) gl_delete_program(g_solid_program);
    if (g_text_program && gl_delete_program) gl_delete_program(g_text_program);
    g_solid_vbo = 0;
    g_text_vbo = 0;
    g_solid_vao = 0;
    g_text_vao = 0;
    g_solid_program = 0;
    g_text_program = 0;
    free(g_vertices);
    g_vertices = NULL;
    g_vertex_capacity = 0;
    g_external = 0;
    g_gl_ready = 0;
    release_gl();
}
