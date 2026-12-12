// Minimal X11 helper for the Linux native smoke test. It avoids xdotool/wmctrl
// so CI only needs Xlib plus an X server.

#define _POSIX_C_SOURCE 200809L

#include <X11/Xlib.h>
#include <X11/Xutil.h>

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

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

static Window resolve(Display *dpy, const char *tag) {
    Window id = 0;
    if (tag[0] == '0' && tag[1] == 'x') {
        id = (Window) strtoul(tag + 2, NULL, 16);
    } else {
        id = find_window(dpy, DefaultRootWindow(dpy), tag);
    }
    if (!id) {
        fprintf(stderr, "x11_ctl: window %s not found\n", tag);
        exit(3);
    }
    return id;
}

static int count_colors(Display *dpy, Window window) {
    XWindowAttributes attrs;
    if (!XGetWindowAttributes(dpy, window, &attrs)) return -1;
    XImage *image = XGetImage(dpy, window, 0, 0, attrs.width, attrs.height,
                              AllPlanes, ZPixmap);
    if (!image) return -1;
    unsigned char seen[1 << 15] = {0};
    int distinct = 0;
    unsigned long samples = 0;
    unsigned long step_x = attrs.width > 320 ? attrs.width / 320 : 1;
    unsigned long step_y = attrs.height > 240 ? attrs.height / 240 : 1;
    for (unsigned long y = 0; y < (unsigned long) attrs.height; y += step_y) {
        for (unsigned long x = 0; x < (unsigned long) attrs.width; x += step_x) {
            unsigned long pixel = XGetPixel(image, (int) x, (int) y);
            unsigned long rgb = (pixel & 0xff) | ((pixel >> 8) & 0xff) << 5 |
                                ((pixel >> 16) & 0xff) << 10;
            unsigned int slot = (unsigned int) (rgb ^ (rgb >> 5)) & 0x7fff;
            if (!seen[slot]) {
                seen[slot] = 1;
                distinct += 1;
            }
            samples += 1;
        }
    }
    XDestroyImage(image);
    fprintf(stdout, "colors=%d samples=%lu width=%d height=%d\n",
            distinct, samples, attrs.width, attrs.height);
    return distinct;
}

int main(int argc, char **argv) {
    if (argc < 3) {
        fprintf(stderr, "usage: %s <find|resize|move|geometry|colors|cycle|a11y|close> <title|0xid> [w h|x y]\n",
                argv[0]);
        return 2;
    }
    Display *dpy = XOpenDisplay(NULL);
    if (!dpy) {
        fprintf(stderr, "x11_ctl: cannot open DISPLAY\n");
        return 4;
    }
    Window window = resolve(dpy, argv[2]);
    int status = 0;
    if (strcmp(argv[1], "find") == 0) {
        printf("0x%lx\n", (unsigned long) window);
    } else if (strcmp(argv[1], "resize") == 0) {
        if (argc < 5) {
            fprintf(stderr, "x11_ctl: resize needs width and height\n");
            status = 2;
        } else {
            XResizeWindow(dpy, window, (unsigned int) atoi(argv[3]),
                          (unsigned int) atoi(argv[4]));
        }
    } else if (strcmp(argv[1], "move") == 0) {
        if (argc < 5) {
            fprintf(stderr, "x11_ctl: move needs x and y\n");
            status = 2;
        } else {
            XMoveWindow(dpy, window, atoi(argv[3]), atoi(argv[4]));
        }
    } else if (strcmp(argv[1], "geometry") == 0) {
        XWindowAttributes attrs;
        XGetWindowAttributes(dpy, window, &attrs);
        printf("%dx%d\n", attrs.width, attrs.height);
    } else if (strcmp(argv[1], "colors") == 0) {
        if (count_colors(dpy, window) < 2) status = 5;
    } else if (strcmp(argv[1], "cycle") == 0) {
        XUnmapWindow(dpy, window);
        XFlush(dpy);
        struct timespec pause = {0, 200000000L};
        nanosleep(&pause, NULL);
        XMapWindow(dpy, window);
    } else if (strcmp(argv[1], "a11y") == 0) {
        Atom prop = XInternAtom(dpy, "_NAXUI_A11Y", False);
        Atom type = 0;
        int format = 0;
        unsigned long nitems = 0;
        unsigned long after = 0;
        unsigned char *data = NULL;
        if (XGetWindowProperty(dpy, window, prop, 0, 65536, False, AnyPropertyType,
                               &type, &format, &nitems, &after, &data) != Success ||
            !data || nitems == 0) {
            if (data) XFree(data);
            fprintf(stderr, "x11_ctl: _NAXUI_A11Y is not set\n");
            status = 5;
        } else {
            printf("%.*s\n", (int) nitems, data);
            XFree(data);
        }
    } else if (strcmp(argv[1], "close") == 0) {
        Atom protocols = XInternAtom(dpy, "WM_PROTOCOLS", False);
        Atom delete_window = XInternAtom(dpy, "WM_DELETE_WINDOW", False);
        XEvent event;
        memset(&event, 0, sizeof(event));
        event.xclient.type = ClientMessage;
        event.xclient.window = window;
        event.xclient.message_type = protocols;
        event.xclient.format = 32;
        event.xclient.data.l[0] = (long) delete_window;
        event.xclient.data.l[1] = CurrentTime;
        if (!XSendEvent(dpy, window, False, NoEventMask, &event)) {
            fprintf(stderr, "x11_ctl: cannot send WM_DELETE_WINDOW to 0x%lx\n",
                    (unsigned long) window);
            status = 5;
        }
    } else {
        fprintf(stderr, "x11_ctl: unknown command %s\n", argv[1]);
        status = 2;
    }
    XFlush(dpy);
    XCloseDisplay(dpy);
    return status;
}
