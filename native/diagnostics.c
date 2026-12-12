#define _POSIX_C_SOURCE 200809L

#include "diagnostics.h"

#include <errno.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if defined(_WIN32)
#include <windows.h>
#else
#include <fcntl.h>
#include <signal.h>
#include <time.h>
#include <unistd.h>
#endif

#if defined(__linux__) || defined(__APPLE__)
#include <execinfo.h>
#endif

#define NAXUI_CRASH_PATH_MAX 512

static int g_initialized;
static int g_crash_installed;
static int g_log_level = NAXUI_LOG_WARN;
static FILE *g_log_file;
static int g_crash_fd = -1;
static char g_crash_path[NAXUI_CRASH_PATH_MAX];

static int diag_streq_ci(const char *a, const char *b) {
    unsigned char ca;
    unsigned char cb;
    if (!a || !b) return 0;
    while (*a && *b) {
        ca = (unsigned char) *a;
        cb = (unsigned char) *b;
        if (ca >= 'A' && ca <= 'Z') ca = (unsigned char) (ca + ('a' - 'A'));
        if (cb >= 'A' && cb <= 'Z') cb = (unsigned char) (cb + ('a' - 'A'));
        if (ca != cb) return 0;
        ++a;
        ++b;
    }
    return *a == '\0' && *b == '\0';
}

const char *naxui_log_level_name(naxui_log_level_t level) {
    switch (level) {
        case NAXUI_LOG_OFF: return "off";
        case NAXUI_LOG_ERROR: return "error";
        case NAXUI_LOG_WARN: return "warn";
        case NAXUI_LOG_INFO: return "info";
        case NAXUI_LOG_DEBUG: return "debug";
        case NAXUI_LOG_TRACE: return "trace";
        default: return "unknown";
    }
}

int naxui_log_level_from_name(const char *name) {
    if (!name || !name[0]) return -1;
    if (diag_streq_ci(name, "off") || diag_streq_ci(name, "none"))
        return NAXUI_LOG_OFF;
    if (diag_streq_ci(name, "error")) return NAXUI_LOG_ERROR;
    if (diag_streq_ci(name, "warn") || diag_streq_ci(name, "warning"))
        return NAXUI_LOG_WARN;
    if (diag_streq_ci(name, "info")) return NAXUI_LOG_INFO;
    if (diag_streq_ci(name, "debug")) return NAXUI_LOG_DEBUG;
    if (diag_streq_ci(name, "trace")) return NAXUI_LOG_TRACE;
    return -1;
}

naxui_log_level_t naxui_log_level(void) {
    return (naxui_log_level_t) g_log_level;
}

static void diag_timestamp(char *out, size_t cap) {
    if (!out || cap == 0) return;
    out[0] = '\0';
#if defined(_WIN32)
    SYSTEMTIME st;
    GetLocalTime(&st);
    snprintf(out, cap, "%04u-%02u-%02uT%02u:%02u:%02u",
             (unsigned) st.wYear, (unsigned) st.wMonth, (unsigned) st.wDay,
             (unsigned) st.wHour, (unsigned) st.wMinute,
             (unsigned) st.wSecond);
#else
    time_t now = time(NULL);
    struct tm tm_value;
    if (localtime_r(&now, &tm_value) == NULL) return;
    strftime(out, cap, "%Y-%m-%dT%H:%M:%S", &tm_value);
#endif
}

static void diag_vwrite(FILE *stream, const char *prefix, const char *tag,
                        const char *fmt, va_list args) {
    char stamp[32];
    va_list copy;
    if (!stream) return;
    diag_timestamp(stamp, sizeof(stamp));
#if defined(_WIN32)
    fprintf(stream, "[naxui][%s][%s][%s] ", stamp, prefix,
            (tag && tag[0]) ? tag : "-");
#else
    flockfile(stream);
    fprintf(stream, "[naxui][%s][%s][%s] ", stamp, prefix,
            (tag && tag[0]) ? tag : "-");
#endif
    va_copy(copy, args);
    vfprintf(stream, fmt, copy);
    va_end(copy);
    fputc('\n', stream);
    fflush(stream);
#if !defined(_WIN32)
    funlockfile(stream);
#endif
}

void naxui_log(naxui_log_level_t level, const char *tag, const char *fmt, ...) {
    va_list args;
    if ((int) level > g_log_level || level == NAXUI_LOG_OFF) return;
    va_start(args, fmt);
    diag_vwrite(stderr, naxui_log_level_name(level), tag, fmt, args);
    va_end(args);
    if (g_log_file) {
        va_start(args, fmt);
        diag_vwrite(g_log_file, naxui_log_level_name(level), tag, fmt, args);
        va_end(args);
    }
}

void naxui_log_message(naxui_log_level_t level, const char *tag,
                       const char *message) {
    naxui_log(level, tag, "%s", message ? message : "");
}

#if defined(_WIN32)

static void diag_write_handle(HANDLE handle, const char *text) {
    DWORD written = 0;
    if (!handle || !text) return;
    WriteFile(handle, text, (DWORD) strlen(text), &written, NULL);
}

static LONG WINAPI diag_unhandled_filter(EXCEPTION_POINTERS *info) {
    char line[256];
    DWORD code = 0;
    uintptr_t address = 0;
    if (info && info->ExceptionRecord) {
        code = info->ExceptionRecord->ExceptionCode;
        address = (uintptr_t) info->ExceptionRecord->ExceptionAddress;
    }
    snprintf(line, sizeof(line),
             "[naxui][fatal] unhandled exception code=0x%08lx address=0x%llx "
             "pid=%lu\n",
             (unsigned long) code, (unsigned long long) address,
             (unsigned long) GetCurrentProcessId());
    diag_write_handle(GetStdHandle(STD_ERROR_HANDLE), line);
    if (g_crash_fd != -1) {
        DWORD written = 0;
        WriteFile((HANDLE) (intptr_t) g_crash_fd, line, (DWORD) strlen(line),
                  &written, NULL);
    }
    return EXCEPTION_EXECUTE_HANDLER;
}

static int diag_install_crash_handler(void) {
    SetUnhandledExceptionFilter(diag_unhandled_filter);
    return 1;
}

#else

static int diag_write_all(int fd, const char *text, size_t length) {
    size_t offset = 0;
    while (offset < length) {
        ssize_t written = write(fd, text + offset, length - offset);
        if (written < 0) {
            if (errno == EINTR) continue;
            return 0;
        }
        offset += (size_t) written;
    }
    return 1;
}

#define DIAG_WRITE_LITERAL(fd, literal) \
    diag_write_all((fd), (literal), sizeof(literal) - 1)

static void diag_write_uint(int fd, unsigned long value) {
    char buffer[32];
    size_t at = sizeof(buffer);
    if (value == 0) {
        diag_write_all(fd, "0", 1);
        return;
    }
    while (value > 0 && at > 0) {
        buffer[--at] = (char) ('0' + (value % 10));
        value /= 10;
    }
    diag_write_all(fd, buffer + at, sizeof(buffer) - at);
}

static void diag_write_hex(int fd, uintptr_t value) {
    static const char digits[] = "0123456789abcdef";
    char buffer[2 + sizeof(uintptr_t) * 2];
    size_t at = sizeof(buffer);
    if (value == 0) {
        diag_write_all(fd, "0x0", 3);
        return;
    }
    while (value > 0 && at > 0) {
        buffer[--at] = digits[value & 0x0f];
        value >>= 4;
    }
    buffer[--at] = 'x';
    buffer[--at] = '0';
    diag_write_all(fd, buffer + at, sizeof(buffer) - at);
}

static volatile sig_atomic_t g_in_crash_handler;

static void diag_signal_handler(int signal_number, siginfo_t *info, void *context) {
    (void) context;
    if (g_in_crash_handler) {
        signal(signal_number, SIG_DFL);
        kill(getpid(), signal_number);
        _exit(128 + signal_number);
        return;
    }
    g_in_crash_handler = 1;

    int fd = STDERR_FILENO;
    if (g_crash_fd != -1) fd = g_crash_fd;
    DIAG_WRITE_LITERAL(fd, "[naxui][fatal] signal ");
    diag_write_uint(fd, (unsigned long) signal_number);
    DIAG_WRITE_LITERAL(fd, " pid=");
    diag_write_uint(fd, (unsigned long) getpid());
    if (info) {
        DIAG_WRITE_LITERAL(fd, " fault=");
        diag_write_hex(fd, (uintptr_t) info->si_addr);
    }
    DIAG_WRITE_LITERAL(fd, "\n");

    if (g_crash_fd != -1 && g_crash_fd != STDERR_FILENO) {
        DIAG_WRITE_LITERAL(STDERR_FILENO, "[naxui][fatal] signal ");
        diag_write_uint(STDERR_FILENO, (unsigned long) signal_number);
        DIAG_WRITE_LITERAL(STDERR_FILENO, " pid=");
        diag_write_uint(STDERR_FILENO, (unsigned long) getpid());
        if (info) {
            DIAG_WRITE_LITERAL(STDERR_FILENO, " fault=");
            diag_write_hex(STDERR_FILENO, (uintptr_t) info->si_addr);
        }
        DIAG_WRITE_LITERAL(STDERR_FILENO, "\n");
    }

#if defined(__linux__) || defined(__APPLE__)
    if (!getenv("NAXUI_BACKTRACE") || strcmp(getenv("NAXUI_BACKTRACE"), "0") != 0) {
        void *frames[64];
        int count = backtrace(frames, 64);
        if (count > 0) {
            backtrace_symbols_fd(frames, count, fd);
        }
    }
#endif

    DIAG_WRITE_LITERAL(fd, "[naxui][fatal] crash report complete\n");
    signal(signal_number, SIG_DFL);
    kill(getpid(), signal_number);
    _exit(128 + signal_number);
}

static int diag_install_crash_handler(void) {
    static const int signals[] = {
        SIGSEGV, SIGABRT, SIGBUS, SIGFPE, SIGILL
    };
    struct sigaction action;
    memset(&action, 0, sizeof(action));
    action.sa_sigaction = diag_signal_handler;
    sigemptyset(&action.sa_mask);
    action.sa_flags = SA_SIGINFO;
    for (size_t i = 0; i < sizeof(signals) / sizeof(signals[0]); ++i) {
        if (sigaction(signals[i], &action, NULL) != 0) return 0;
    }
    return 1;
}

#endif

void naxui_diag_init(void) {
    const char *level;
    const char *log_path;
    const char *crash_path;
    if (g_initialized) return;
    g_initialized = 1;

    level = getenv("NAXUI_LOG_LEVEL");
    if (level && level[0]) {
        int parsed = naxui_log_level_from_name(level);
        if (parsed >= 0) g_log_level = parsed;
    }

    log_path = getenv("NAXUI_LOG_FILE");
    if (log_path && log_path[0]) {
        g_log_file = fopen(log_path, "a");
        if (g_log_file) setvbuf(g_log_file, NULL, _IOLBF, 0);
    }

    if (!getenv("NAXUI_DISABLE_CRASH_HANDLER")) {
        crash_path = getenv("NAXUI_CRASH_LOG");
        if (crash_path && crash_path[0]) {
            snprintf(g_crash_path, sizeof(g_crash_path), "%s", crash_path);
        }
#if defined(_WIN32)
        g_crash_fd = -1;
#else
        if (g_crash_path[0]) {
            g_crash_fd = open(g_crash_path, O_WRONLY | O_CREAT | O_APPEND, 0600);
        }
#endif
        g_crash_installed = diag_install_crash_handler();
    }

    naxui_log(NAXUI_LOG_DEBUG, "diag",
              "initialized level=%s crash=%s crash_log=%s",
              naxui_log_level_name((naxui_log_level_t) g_log_level),
              g_crash_installed ? "on" : "off",
              g_crash_path[0] ? g_crash_path : "-");
}

void naxui_diag_shutdown(void) {
    if (!g_initialized) return;
#if !defined(_WIN32)
    if (g_crash_fd != -1) {
        close(g_crash_fd);
        g_crash_fd = -1;
    }
#endif
    if (g_log_file) {
        fflush(g_log_file);
        fclose(g_log_file);
        g_log_file = NULL;
    }
    g_initialized = 0;
}

int naxui_crash_handler_installed(void) {
    return g_crash_installed;
}

const char *naxui_crash_log_path(void) {
    return g_crash_path[0] ? g_crash_path : NULL;
}

#if defined(__GNUC__) || defined(__clang__)
__attribute__((constructor)) static void naxui_diag_constructor(void) {
    naxui_diag_init();
}

__attribute__((destructor)) static void naxui_diag_destructor(void) {
    naxui_diag_shutdown();
}
#endif
