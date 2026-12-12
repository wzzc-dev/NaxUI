// Compile-time backend descriptor.
//
// Linux (GTK3), Windows (Win32 + GDI), and macOS (Cocoa + Metal present with a
// CoreGraphics fallback) have target-machine runtime evidence. The portable
// entry is a scaffold that keeps the Nax API/link surface stable and reports
// itself as not runtime-verified.

#include "platform.h"
#include <stddef.h>
#include <stdatomic.h>
#include <stdint.h>

static _Atomic uint64_t nu_view_revision;
void nu_post_wake(void);

void nu_invalidate_view(void) {
    atomic_fetch_add_explicit(&nu_view_revision, 1, memory_order_release);
#if defined(__APPLE__) && !defined(NAXUI_PORTABLE)
    nu_post_wake();
#endif
}

uint64_t nu_view_version(void) {
    return atomic_load_explicit(&nu_view_revision, memory_order_acquire);
}

#if !defined(__APPLE__) || defined(NAXUI_PORTABLE)
const int *nu_wrap_text(const char *text, int length, int size, int bold,
                        int width, int *count) {
    (void)text;
    (void)length;
    (void)size;
    (void)bold;
    (void)width;
    *count = 0;
    return NULL;
}

int nu_wait_idle(int timeout_ms) {
    (void)timeout_ms;
    return 0;
}
#endif

#if defined(NAXUI_PORTABLE)

const char *nu_backend_name(void) {
    return "portable-stub";
}

int nu_backend_runtime_verified(void) {
    return 0;
}

#elif defined(__linux__)

const char *nu_linux_active_backend_name(void);
int nu_linux_backend_runtime_verified(void);

const char *nu_backend_name(void) {
    return nu_linux_active_backend_name();
}

int nu_backend_runtime_verified(void) {
    return nu_linux_backend_runtime_verified();
}

#elif defined(__APPLE__)

const char *nu_backend_name(void) {
    return "macos-cocoa-metal-coregraphics";
}

int nu_backend_runtime_verified(void) {
    return 1;
}

#elif defined(_WIN32)

const char *nu_win32_active_backend_name(void);

const char *nu_backend_name(void) {
    return nu_win32_active_backend_name();
}

int nu_backend_runtime_verified(void) {
    return 1;
}

#else

const char *nu_backend_name(void) {
    return "portable-stub";
}

int nu_backend_runtime_verified(void) {
    return 0;
}

#endif

#if defined(__linux__) && !defined(NAXUI_PORTABLE)

const char *ntx_color_emoji_state(void);
const char *ntx_color_emoji_font(void);
const char *ntx_color_emoji_font_path(void);

const char *nu_color_emoji_state(void) {
    return ntx_color_emoji_state();
}

const char *nu_color_emoji_font(void) {
    return ntx_color_emoji_font();
}

const char *nu_color_emoji_font_path(void) {
    return ntx_color_emoji_font_path();
}

#elif defined(__APPLE__)

const char *nu_color_emoji_state(void) {
    return "color";
}

const char *nu_color_emoji_font(void) {
    return "Apple Color Emoji";
}

const char *nu_color_emoji_font_path(void) {
    return "";
}

#else

const char *nu_color_emoji_state(void) {
    return "unavailable";
}

const char *nu_color_emoji_font(void) {
    return "";
}

const char *nu_color_emoji_font_path(void) {
    return "";
}

#endif
