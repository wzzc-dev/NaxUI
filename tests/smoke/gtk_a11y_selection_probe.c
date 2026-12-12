// Minimal GTK/AT-SPI probe that drives real NaxUI caret/selection state.
// It publishes one known text node, then changes its byte offsets through the
// same nu_set_a11y_selection entry point the Nax runtime uses.

#define _DEFAULT_SOURCE

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

int nu_open(int width, int height, const char *title);
void nu_close(void);
int nu_poll(void);
void nu_set_a11y_json(const char *json);
void nu_set_a11y_selection(const char *path, int byte_anchor,
                           int byte_caret, int active);

static int exit_requested(const char *path) {
    return path && access(path, F_OK) == 0;
}

static void pump_for(int milliseconds, const char *exit_path) {
    for (int elapsed = 0; elapsed < milliseconds; elapsed += 10) {
        nu_poll();
        usleep(10000);
        if (exit_requested(exit_path)) return;
    }
}

int main(void) {
    setenv("NAXUI_NATIVE", "gtk", 1);
    const char *title = getenv("NAXUI_SELECTION_TITLE");
    if (!title) title = "NaxUI AT-SPI Selection Probe";
    const char *exit_path = getenv("NAXUI_SELECTION_EXIT_FILE");
    const char *a11y =
        "{\"path\":\"\",\"role\":\"group\",\"label\":\"NaxUI selection\","
        "\"hint\":\"AT-SPI selection smoke\",\"actionable\":false,"
        "\"children\":[{\"path\":\"0\",\"role\":\"textbox\",\"label\":\"文本\","
        "\"hint\":\"selection smoke\",\"value\":\"你好🙂B\","
        "\"actionable\":false,\"children\":[]}]}";

    if (!nu_open(420, 260, title)) {
        fprintf(stderr, "selection-probe: fail: GTK3 window backend unavailable\n");
        return 1;
    }
    nu_set_a11y_json(a11y);
    pump_for(300, exit_path);

    // Text "你好🙂B" is 11 UTF-8 bytes but 4 Unicode characters. Anchor at the
    // end and caret after "你" form a reverse selection [1, 4) in characters.
    nu_set_a11y_selection("0", 11, 3, 1);
    printf("selection-probe: phase=reverse text=你好🙂B bytes=11 chars=4 "
           "anchor=11 caret=3 active=1\n");
    fflush(stdout);
    pump_for(4000, exit_path);

    // Both endpoints clamp to the character count, leaving no selection.
    nu_set_a11y_selection("0", 999, 999, 1);
    printf("selection-probe: phase=clamped-empty caret=999 anchor=999 active=1\n");
    fflush(stdout);
    pump_for(3000, exit_path);

    // A negative anchor clamps to 0, so the selection covers the whole text.
    nu_set_a11y_selection("0", -5, 999, 1);
    printf("selection-probe: phase=clamped-full anchor=-5 caret=999 active=1\n");
    fflush(stdout);
    pump_for(3000, exit_path);

    // No active target/caret must fall back to the text end without a selection.
    nu_set_a11y_selection("0", 0, -1, 0);
    printf("selection-probe: phase=inactive caret=-1 anchor=0 active=0\n");
    fflush(stdout);
    for (;;) {
        nu_poll();
        usleep(50000);
        if (exit_requested(exit_path)) break;
    }
    nu_close();
    return 0;
}
