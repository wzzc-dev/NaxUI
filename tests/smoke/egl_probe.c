// Dependency-free EGL/GLES renderer probe for Linux CI and GPU bring-up.
// EGL and GLES are loaded with dlopen so the probe needs runtime libraries
// only, matching the NaxUI native and GPU backends.

#define _POSIX_C_SOURCE 200809L

#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef void *EGLDisplay;
typedef void *EGLSurface;
typedef void *EGLContext;
typedef void *EGLConfig;
typedef int EGLint;
typedef unsigned int EGLenum;
typedef unsigned int GLenum;

#define EGL_DEFAULT_DISPLAY ((void *) 0)
#define EGL_NONE 0x3038
#define EGL_VENDOR 0x3053
#define EGL_VERSION 0x3054
#define EGL_CLIENT_APIS 0x308D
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

#define GL_VENDOR 0x1F00
#define GL_RENDERER 0x1F01
#define GL_VERSION 0x1F02
#define GL_SHADING_LANGUAGE_VERSION 0x8B8C

typedef EGLDisplay (*PFN_eglGetDisplay)(void *);
typedef EGLDisplay (*PFN_eglGetPlatformDisplay)(EGLenum, void *, const EGLint *);
typedef int (*PFN_eglInitialize)(EGLDisplay, EGLint *, EGLint *);
typedef const char *(*PFN_eglQueryString)(EGLDisplay, EGLint);
typedef int (*PFN_eglChooseConfig)(EGLDisplay, const EGLint *, EGLConfig *, EGLint, EGLint *);
typedef EGLSurface (*PFN_eglCreatePbufferSurface)(EGLDisplay, EGLConfig, const EGLint *);
typedef EGLContext (*PFN_eglCreateContext)(EGLDisplay, EGLConfig, EGLContext, const EGLint *);
typedef int (*PFN_eglMakeCurrent)(EGLDisplay, EGLSurface, EGLSurface, EGLContext);
typedef int (*PFN_eglDestroySurface)(EGLDisplay, EGLSurface);
typedef int (*PFN_eglDestroyContext)(EGLDisplay, EGLContext);
typedef int (*PFN_eglTerminate)(EGLDisplay);
typedef const unsigned char *(*PFN_glGetString)(GLenum);

static void *load_symbol(void *lib, const char *name) {
    return lib ? dlsym(lib, name) : NULL;
}

static const char *egl_string(PFN_eglQueryString query, EGLDisplay display,
                              EGLint name) {
    const char *value = query ? query(display, name) : NULL;
    return value ? value : "?";
}

int main(void) {
    void *egl_lib = dlopen("libEGL.so.1", RTLD_NOW);
    if (!egl_lib) {
        fprintf(stderr, "egl-probe: cannot load libEGL.so.1\n");
        return 3;
    }
    PFN_eglGetDisplay get_display =
        (PFN_eglGetDisplay) load_symbol(egl_lib, "eglGetDisplay");
    PFN_eglGetPlatformDisplay get_platform_display =
        (PFN_eglGetPlatformDisplay) load_symbol(egl_lib, "eglGetPlatformDisplay");
    PFN_eglInitialize initialize =
        (PFN_eglInitialize) load_symbol(egl_lib, "eglInitialize");
    PFN_eglQueryString query =
        (PFN_eglQueryString) load_symbol(egl_lib, "eglQueryString");
    PFN_eglChooseConfig choose_config =
        (PFN_eglChooseConfig) load_symbol(egl_lib, "eglChooseConfig");
    PFN_eglCreatePbufferSurface create_pbuffer =
        (PFN_eglCreatePbufferSurface) load_symbol(egl_lib, "eglCreatePbufferSurface");
    PFN_eglCreateContext create_context =
        (PFN_eglCreateContext) load_symbol(egl_lib, "eglCreateContext");
    PFN_eglMakeCurrent make_current =
        (PFN_eglMakeCurrent) load_symbol(egl_lib, "eglMakeCurrent");
    PFN_eglDestroySurface destroy_surface =
        (PFN_eglDestroySurface) load_symbol(egl_lib, "eglDestroySurface");
    PFN_eglDestroyContext destroy_context =
        (PFN_eglDestroyContext) load_symbol(egl_lib, "eglDestroyContext");
    PFN_eglTerminate terminate =
        (PFN_eglTerminate) load_symbol(egl_lib, "eglTerminate");
    if (!get_display || !initialize || !query || !choose_config || !create_pbuffer ||
        !create_context || !make_current) {
        fprintf(stderr, "egl-probe: libEGL.so.1 is missing required symbols\n");
        dlclose(egl_lib);
        return 3;
    }

    EGLint major = 0;
    EGLint minor = 0;
    EGLDisplay display = get_display(EGL_DEFAULT_DISPLAY);
    if (!display || !initialize(display, &major, &minor)) {
        display = get_platform_display
                      ? get_platform_display(EGL_PLATFORM_SURFACELESS_MESA, NULL, NULL)
                      : NULL;
        if (!display || !initialize(display, &major, &minor)) {
            fprintf(stderr, "egl-probe: EGL display initialization failed\n");
            dlclose(egl_lib);
            return 3;
        }
    }
    printf("egl-probe: EGL_VENDOR=%s\n", egl_string(query, display, EGL_VENDOR));
    printf("egl-probe: EGL_VERSION=%s\n", egl_string(query, display, EGL_VERSION));
    printf("egl-probe: EGL_CLIENT_APIS=%s\n",
           egl_string(query, display, EGL_CLIENT_APIS));
    printf("egl-probe: EGL_CONNECTION=%d.%d\n", major, minor);

    EGLint config_attrs[] = {
        EGL_SURFACE_TYPE, EGL_PBUFFER_BIT,
        EGL_RENDERABLE_TYPE, EGL_OPENGL_ES2_BIT,
        EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_ALPHA_SIZE, 8,
        EGL_NONE
    };
    EGLConfig config = NULL;
    EGLint count = 0;
    if (!choose_config(display, config_attrs, &config, 1, &count) || count < 1) {
        fprintf(stderr, "egl-probe: no EGL/GLES2 config\n");
        if (terminate) terminate(display);
        dlclose(egl_lib);
        return 3;
    }
    EGLint surface_attrs[] = {EGL_WIDTH, 16, EGL_HEIGHT, 16, EGL_NONE};
    EGLSurface surface = create_pbuffer(display, config, surface_attrs);
    EGLint context_attrs[] = {EGL_CONTEXT_CLIENT_VERSION, 2, EGL_NONE};
    EGLContext context = create_context(display, config, NULL, context_attrs);
    if (!surface || !context || !make_current(display, surface, surface, context)) {
        fprintf(stderr, "egl-probe: EGL/GLES2 context creation failed\n");
        if (surface && destroy_surface) destroy_surface(display, surface);
        if (context && destroy_context) destroy_context(display, context);
        if (terminate) terminate(display);
        dlclose(egl_lib);
        return 3;
    }

    void *gles_lib = dlopen("libGLESv2.so.2", RTLD_NOW);
    PFN_glGetString gl_get_string =
        (PFN_glGetString) load_symbol(gles_lib, "glGetString");
    if (!gl_get_string) {
        gl_get_string = (PFN_glGetString) load_symbol(egl_lib, "glGetString");
    }
    if (!gles_lib || !gl_get_string) {
        fprintf(stderr, "egl-probe: cannot load glGetString\n");
        if (gles_lib) dlclose(gles_lib);
        if (destroy_surface) destroy_surface(display, surface);
        if (destroy_context) destroy_context(display, context);
        if (terminate) terminate(display);
        dlclose(egl_lib);
        return 3;
    }
    const unsigned char *gl_vendor = gl_get_string(GL_VENDOR);
    const unsigned char *gl_renderer = gl_get_string(GL_RENDERER);
    const unsigned char *gl_version = gl_get_string(GL_VERSION);
    const unsigned char *gl_sl = gl_get_string(GL_SHADING_LANGUAGE_VERSION);
    printf("egl-probe: GL_VENDOR=%s\n", gl_vendor ? (const char *) gl_vendor : "?");
    printf("egl-probe: GL_RENDERER=%s\n", gl_renderer ? (const char *) gl_renderer : "?");
    printf("egl-probe: GL_VERSION=%s\n", gl_version ? (const char *) gl_version : "?");
    printf("egl-probe: GLSL=%s\n", gl_sl ? (const char *) gl_sl : "?");

    if (make_current) make_current(display, NULL, NULL, NULL);
    if (destroy_surface) destroy_surface(display, surface);
    if (destroy_context) destroy_context(display, context);
    if (terminate) terminate(display);
    dlclose(gles_lib);
    dlclose(egl_lib);
    return 0;
}
