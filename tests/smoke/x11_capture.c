// Capture an X11 window or the root drawable to PNG for runtime smoke tests.
// Xvfb's 24-bit TrueColor visuals are the supported target.

#define _POSIX_C_SOURCE 200809L

#include <X11/Xlib.h>
#include <X11/Xutil.h>

#include <png.h>

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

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

static unsigned int channel(unsigned long pixel, unsigned long mask) {
    if (!mask) return 0;
    unsigned long shifted = pixel & mask;
    int bits = 0;
    while ((mask >> bits) != 0) bits += 1;
    unsigned long max = mask >> (bits - 8 > 0 ? bits - 8 : 0);
    unsigned long value = shifted >> (bits - 8 > 0 ? bits - 8 : 0);
    if (max == 0) return 0;
    return (unsigned int) (value * 255 / max);
}

static int write_png(const char *path, XImage *image, int width, int height) {
    FILE *fp = fopen(path, "wb");
    if (!fp) {
        fprintf(stderr, "x11_capture: cannot write %s\n", path);
        return 0;
    }
    png_structp png = png_create_write_struct(PNG_LIBPNG_VER_STRING, NULL, NULL, NULL);
    png_infop info = png ? png_create_info_struct(png) : NULL;
    unsigned char *row = (unsigned char *) malloc((size_t) width * 3);
    if (!png || !info || !row) {
        if (png) png_destroy_write_struct(&png, info ? &info : NULL);
        free(row);
        fclose(fp);
        return 0;
    }
    if (setjmp(png_jmpbuf(png))) {
        png_destroy_write_struct(&png, &info);
        free(row);
        fclose(fp);
        return 0;
    }
    png_init_io(png, fp);
    png_set_IHDR(png, info, (png_uint_32) width, (png_uint_32) height, 8,
                 PNG_COLOR_TYPE_RGB, PNG_INTERLACE_NONE,
                 PNG_COMPRESSION_TYPE_DEFAULT, PNG_FILTER_TYPE_DEFAULT);
    png_write_info(png, info);
    for (int y = 0; y < height; ++y) {
        for (int x = 0; x < width; ++x) {
            unsigned long pixel = XGetPixel(image, x, y);
            row[x * 3 + 0] = (unsigned char) channel(pixel, image->red_mask);
            row[x * 3 + 1] = (unsigned char) channel(pixel, image->green_mask);
            row[x * 3 + 2] = (unsigned char) channel(pixel, image->blue_mask);
        }
        png_write_row(png, row);
    }
    png_write_end(png, NULL);
    png_destroy_write_struct(&png, &info);
    free(row);
    fclose(fp);
    return 1;
}

int main(int argc, char **argv) {
    if (argc != 3) {
        fprintf(stderr, "usage: %s <title|root|0xid> <out.png>\n", argv[0]);
        return 2;
    }
    Display *dpy = XOpenDisplay(NULL);
    if (!dpy) {
        fprintf(stderr, "x11_capture: cannot open DISPLAY\n");
        return 4;
    }
    Window target = 0;
    if (strcmp(argv[1], "root") == 0) {
        target = DefaultRootWindow(dpy);
    } else if (argv[1][0] == '0' && argv[1][1] == 'x') {
        target = (Window) strtoul(argv[1] + 2, NULL, 16);
    } else {
        target = find_window(dpy, DefaultRootWindow(dpy), argv[1]);
    }
    XWindowAttributes attrs;
    if (!target || !XGetWindowAttributes(dpy, target, &attrs)) {
        fprintf(stderr, "x11_capture: window %s not found\n", argv[1]);
        XCloseDisplay(dpy);
        return 3;
    }
    XImage *image = XGetImage(dpy, target, 0, 0, attrs.width, attrs.height,
                              AllPlanes, ZPixmap);
    if (!image) {
        fprintf(stderr, "x11_capture: XGetImage failed for %s\n", argv[1]);
        XCloseDisplay(dpy);
        return 5;
    }
    unsigned char seen[1 << 15] = {0};
    int distinct = 0;
    for (int y = 0; y < attrs.height; ++y) {
        for (int x = 0; x < attrs.width; ++x) {
            unsigned long pixel = XGetPixel(image, x, y);
            unsigned int r = channel(pixel, image->red_mask);
            unsigned int g = channel(pixel, image->green_mask);
            unsigned int b = channel(pixel, image->blue_mask);
            unsigned int slot = (unsigned int) ((r * 31 + g * 17 + b * 7) & 0x7fff);
            if (!seen[slot]) {
                seen[slot] = 1;
                distinct += 1;
            }
        }
    }
    int ok = write_png(argv[2], image, attrs.width, attrs.height);
    XDestroyImage(image);
    XCloseDisplay(dpy);
    if (!ok) return 6;
    struct stat st;
    if (stat(argv[2], &st) != 0 || st.st_size <= 0) {
        fprintf(stderr, "x11_capture: empty PNG %s\n", argv[2]);
        return 6;
    }
    printf("capture=%dx%d distinct=%d bytes=%ld path=%s\n",
           attrs.width, attrs.height, distinct, (long) st.st_size, argv[2]);
    return 0;
}
