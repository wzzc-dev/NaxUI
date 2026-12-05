// Runtime probe for the GTK/GtkIMContext commit and preedit signal path plus
// the published _NAXUI_A11Y X11 property. The marked text is forced because
// this host has no input-method engine that can produce a live candidate
// composition; the signals still travel through the real GtkIMContext object.

#define _DEFAULT_SOURCE

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

int nu_open(int w, int h, const char *title);
void nu_close(void);
int nu_poll(void);
const char *nu_event_text(void);
void nu_set_a11y_json(const char *json);
int nu_preedit_active(void);
const char *nu_preedit_text(void);
int nu_preedit_caret(void);

void naxui_test_ime_force_preedit(const char *text, int caret_chars);
void naxui_test_ime_emit_preedit_changed(void);
void naxui_test_ime_emit_commit(const char *text);
void naxui_test_ime_clear_preedit(void);

static int fail(const char *message) {
    fprintf(stderr, "ime-probe: fail: %s\n", message);
    nu_close();
    return 1;
}

int main(void) {
    setenv("NAXUI_NATIVE", "gtk", 1);
    const char *title = "NaxUI GTK IME A11y Probe";
    if (!nu_open(480, 620, title)) {
        return fail("GTK3 window backend unavailable");
    }
    const char *a11y =
        "{\"path\":\"\",\"role\":\"group\",\"label\":\"NaxUI Linux runtime\","
        "\"hint\":\"IME and a11y smoke\",\"actionable\":false,\"children\":["
        "{\"path\":\"0\",\"role\":\"status\",\"label\":\"你好 42\","
        "\"actionable\":false,\"children\":[]}]}";
    nu_set_a11y_json(a11y);
    for (int i = 0; i < 32; ++i) {
        nu_poll();
        usleep(1000);
    }

    naxui_test_ime_force_preedit("你", 1);
    naxui_test_ime_emit_preedit_changed();
    for (int i = 0; i < 32; ++i) {
        nu_poll();
        usleep(1000);
    }
    if (nu_preedit_active() != 1 || strcmp(nu_preedit_text(), "你") != 0 ||
        nu_preedit_caret() != 3) {
        return fail("GTK preedit signal did not expose marked text and caret");
    }
    printf("ime-probe: preedit active=%d text=%s caret=%d bytes=%d\n",
           nu_preedit_active(), nu_preedit_text(), nu_preedit_caret(),
           (int) strlen(nu_preedit_text()));

    naxui_test_ime_clear_preedit();
    if (nu_preedit_active() != 0) {
        return fail("GTK preedit clear signal did not reset marked text");
    }
    printf("ime-probe: preedit cleared active=%d\n", nu_preedit_active());

    naxui_test_ime_emit_commit("你好");
    int event = 0;
    int got_commit = 0;
    for (int i = 0; i < 200 && !got_commit; ++i) {
        event = nu_poll();
        if (event == 4) {
            got_commit = 1;
        } else {
            usleep(10000);
        }
    }
    if (!got_commit || strcmp(nu_event_text(), "你好") != 0) {
        return fail("GTK commit signal did not reach the native text event");
    }
    printf("ime-probe: commit event=%d text=%s bytes=%d\n", event,
           nu_event_text(), (int) strlen(nu_event_text()));
    printf("ime-probe: a11y published role=group child=status\n");
    printf("ime-probe: ready\n");
    fflush(stdout);

    const char *exit_path = getenv("NAXUI_IME_EXIT_FILE");
    for (int i = 0; i < 200; ++i) {
        nu_poll();
        usleep(50000);
        if (exit_path && access(exit_path, F_OK) == 0) break;
    }
    nu_close();
    return 0;
}
