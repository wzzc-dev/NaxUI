// Compile-time backend descriptor.
//
// Linux (GTK3) and Windows (Win32 + GDI) are runtime-verified backends.
// macOS and portable entries are scaffolds that keep the Nax API/link surface
// stable; they are explicitly reported as not runtime-verified until a target
// machine runs them.

#include "platform.h"

#if defined(NAXUI_PORTABLE)

const char *nu_backend_name(void) {
    return "portable-stub";
}

int nu_backend_runtime_verified(void) {
    return 0;
}

#elif defined(__linux__)

const char *nu_backend_name(void) {
    return "linux-gtk3";
}

int nu_backend_runtime_verified(void) {
    return 1;
}

#elif defined(__APPLE__)

const char *nu_backend_name(void) {
    return "macos-metal-scaffold";
}

int nu_backend_runtime_verified(void) {
    return 0;
}

#elif defined(_WIN32)

const char *nu_backend_name(void) {
    return "windows-win32-gdi";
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
