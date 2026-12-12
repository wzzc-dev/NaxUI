// Process-wide diagnostics for the native backends.
//
// This is intentionally small and dependency-free: it gives native code one
// logging path with a runtime-selectable level, and installs best-effort crash
// handlers that leave a report on stderr and, when configured, in a crash log.
// Nax-level code keeps using println; this layer covers the C/Objective-C/
// Win32 side where a failed backend call would otherwise disappear.

#ifndef NAXUI_DIAGNOSTICS_H
#define NAXUI_DIAGNOSTICS_H

#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
    NAXUI_LOG_OFF = 0,
    NAXUI_LOG_ERROR = 1,
    NAXUI_LOG_WARN = 2,
    NAXUI_LOG_INFO = 3,
    NAXUI_LOG_DEBUG = 4,
    NAXUI_LOG_TRACE = 5
} naxui_log_level_t;

// Idempotent. Reads NAXUI_LOG_LEVEL, NAXUI_LOG_FILE, NAXUI_CRASH_LOG,
// NAXUI_DISABLE_CRASH_HANDLER and NAXUI_BACKTRACE.
void naxui_diag_init(void);
void naxui_diag_shutdown(void);

naxui_log_level_t naxui_log_level(void);
const char *naxui_log_level_name(naxui_log_level_t level);
int naxui_log_level_from_name(const char *name);

void naxui_log(naxui_log_level_t level, const char *tag, const char *fmt, ...);
void naxui_log_message(naxui_log_level_t level, const char *tag,
                       const char *message);

int naxui_crash_handler_installed(void);
const char *naxui_crash_log_path(void);

#define NAXUI_LOG_ERROR(tag, ...) \
    naxui_log(NAXUI_LOG_ERROR, (tag), __VA_ARGS__)
#define NAXUI_LOG_WARN(tag, ...) \
    naxui_log(NAXUI_LOG_WARN, (tag), __VA_ARGS__)
#define NAXUI_LOG_INFO(tag, ...) \
    naxui_log(NAXUI_LOG_INFO, (tag), __VA_ARGS__)
#define NAXUI_LOG_DEBUG(tag, ...) \
    naxui_log(NAXUI_LOG_DEBUG, (tag), __VA_ARGS__)
#define NAXUI_LOG_TRACE(tag, ...) \
    naxui_log(NAXUI_LOG_TRACE, (tag), __VA_ARGS__)

#ifdef __cplusplus
}
#endif

#endif
