#define _POSIX_C_SOURCE 200809L

#include "diagnostics.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int main(int argc, char **argv) {
    setenv("NAXUI_LOG_LEVEL", "debug", 1);
    naxui_diag_shutdown();
    naxui_diag_init();
    if (!naxui_crash_handler_installed()) {
        fprintf(stderr, "diagnostics smoke: crash handler was not installed\n");
        return 1;
    }
    if (naxui_log_level() != NAXUI_LOG_DEBUG) {
        fprintf(stderr, "diagnostics smoke: log level was not parsed\n");
        return 1;
    }
    naxui_log_message(NAXUI_LOG_INFO, "smoke", "structured logging works");
    naxui_log(NAXUI_LOG_DEBUG, "smoke", "value=%d", 42);
    if (argc > 1 && strcmp(argv[1], "--crash") == 0) {
        volatile int *fault = (volatile int *) 0;
        *fault = 1;
        return 2;
    }
    printf("diagnostics-smoke: ok\n");
    return 0;
}
