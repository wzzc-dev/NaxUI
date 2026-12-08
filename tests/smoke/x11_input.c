// Send XTest keyboard input to a named X11 window.

#define _POSIX_C_SOURCE 200809L

#include <X11/Xlib.h>
#include <X11/keysym.h>
#include <X11/extensions/XTest.h>

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

static Window find_window(Display *dpy, Window window, const char *needle) {
    char *name = NULL;
    if (XFetchName(dpy, window, &name) && name) {
        int match = strstr(name, needle) != NULL;
        XFree(name);
        if (match) return window;
    }
    Window root = 0;
    Window parent = 0;
    Window *children = NULL;
    unsigned int count = 0;
    if (!XQueryTree(dpy, window, &root, &parent, &children, &count)) return 0;
    Window found = 0;
    for (unsigned int i = 0; i < count && !found; ++i) {
        found = find_window(dpy, children[i], needle);
    }
    if (children) XFree(children);
    return found;
}

static KeySym key_for_name(const char *name) {
    if (strcmp(name, "tab") == 0) return XK_Tab;
    if (strcmp(name, "space") == 0) return XK_space;
    if (strcmp(name, "enter") == 0) return XK_Return;
    if (strcmp(name, "escape") == 0) return XK_Escape;
    if (strcmp(name, "up") == 0) return XK_Up;
    if (strcmp(name, "down") == 0) return XK_Down;
    if (strcmp(name, "left") == 0) return XK_Left;
    if (strcmp(name, "right") == 0) return XK_Right;
    if (strcmp(name, "home") == 0) return XK_Home;
    if (strcmp(name, "end") == 0) return XK_End;
    if (strcmp(name, "shift") == 0) return XK_Shift_L;
    return XStringToKeysym(name);
}

static void pause_ms(long milliseconds) {
    struct timespec pause = {
        .tv_sec = milliseconds / 1000,
        .tv_nsec = (milliseconds % 1000) * 1000000L,
    };
    nanosleep(&pause, NULL);
}

static int send_key(Display *dpy, const char *spec) {
    char *copy = strdup(spec);
    if (!copy) return 0;
    char *parts[4] = {0};
    int count = 0;
    char *save = NULL;
    for (char *part = strtok_r(copy, "+", &save);
         part && count < 4;
         part = strtok_r(NULL, "+", &save)) {
        parts[count++] = part;
    }
    if (count == 0) {
        free(copy);
        return 0;
    }
    KeyCode modifier = 0;
    const char *key_name = parts[count - 1];
    if (count > 1) {
        KeySym modifier_sym = key_for_name(parts[0]);
        if (modifier_sym == NoSymbol) {
            fprintf(stderr, "x11_input: unknown modifier %s\n", parts[0]);
            free(copy);
            return 0;
        }
        modifier = XKeysymToKeycode(dpy, modifier_sym);
    }
    KeySym key_sym = key_for_name(key_name);
    KeyCode key = XKeysymToKeycode(dpy, key_sym);
    if (key == 0) {
        fprintf(stderr, "x11_input: unknown key %s\n", key_name);
        free(copy);
        return 0;
    }
    if (modifier) {
        XTestFakeKeyEvent(dpy, modifier, True, CurrentTime);
        XFlush(dpy);
        pause_ms(40);
    }
    XTestFakeKeyEvent(dpy, key, True, CurrentTime);
    XFlush(dpy);
    pause_ms(40);
    XTestFakeKeyEvent(dpy, key, False, CurrentTime);
    XFlush(dpy);
    pause_ms(40);
    if (modifier) {
        XTestFakeKeyEvent(dpy, modifier, False, CurrentTime);
        XFlush(dpy);
        pause_ms(40);
    }
    free(copy);
    return 1;
}

int main(int argc, char **argv) {
    if (argc < 3) {
        fprintf(stderr,
                "usage: %s focus <title> [key ...]\n"
                "       %s send <key> [key ...]\n",
                argv[0], argv[0]);
        return 2;
    }
    int send_only = strcmp(argv[1], "send") == 0;
    if (!send_only && strcmp(argv[1], "focus") != 0) {
        fprintf(stderr, "x11_input: unknown command %s\n", argv[1]);
        return 2;
    }
    Display *dpy = XOpenDisplay(NULL);
    if (!dpy) {
        fprintf(stderr, "x11_input: cannot open DISPLAY\n");
        return 4;
    }
    int first_key = 2;
    if (!send_only) {
        Window window = find_window(dpy, DefaultRootWindow(dpy), argv[2]);
        if (!window) {
            fprintf(stderr, "x11_input: window %s not found\n", argv[2]);
            XCloseDisplay(dpy);
            return 3;
        }
        XRaiseWindow(dpy, window);
        XSetInputFocus(dpy, window, RevertToParent, CurrentTime);
        XFlush(dpy);
        struct timespec settle = {0, 250000000L};
        nanosleep(&settle, NULL);
        first_key = 3;
    }
    int ok = 1;
    for (int i = first_key; i < argc; ++i) {
        if (!send_key(dpy, argv[i])) ok = 0;
    }
    XSync(dpy, False);
    XCloseDisplay(dpy);
    return ok ? 0 : 1;
}
