#include "platform.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

typedef struct _cairo cairo_t;

void ng_test_begin_queue(int w, int h);
void ng_test_reset_queue(void);
void ng_test_end_queue(void);
void nu_gpu_test_begin_queue(int w, int h);
void nu_gpu_test_reset_queue(void);
void nu_gpu_test_end_queue(void);

void ng_rect(int x, int y, int w, int h, int rgb, int alpha, int radius);
void ng_text(int x, int y, const char *text, int size, int bold, int rgb,
             int alpha);
int ng_image(int x, int y, int w, int h, const char *path, int opacity);
void ng_push_clip(int x, int y, int w, int h);

void nu_gpu_rect(int x, int y, int w, int h, int rgb, int alpha, int radius);
void nu_gpu_text(int x, int y, const char *text, int size, int bold, int rgb,
                 int alpha);
int nu_gpu_image(int x, int y, int w, int h, const char *path, int opacity);
void nu_gpu_push_clip(int x, int y, int w, int h);

int ntx_render_text(const char *text, int size, int bold, int rgb, int alpha,
                    unsigned char **pixels, int *out_w, int *out_h) {
    (void) text;
    (void) size;
    (void) bold;
    (void) rgb;
    (void) alpha;
    if (pixels) *pixels = NULL;
    if (out_w) *out_w = 0;
    if (out_h) *out_h = 0;
    return 0;
}

int ntx_render_text_styled(const char *text, int size, int bold, int italic,
                           int rgb, int alpha, unsigned char **pixels,
                           int *out_w, int *out_h) {
    (void) italic;
    return ntx_render_text(text, size, bold, rgb, alpha, pixels, out_w, out_h);
}

void ntx_draw_text(cairo_t *cr, const char *text, int x, int y, int size,
                   int bold, int rgb, int alpha) {
    (void) cr;
    (void) text;
    (void) x;
    (void) y;
    (void) size;
    (void) bold;
    (void) rgb;
    (void) alpha;
}

static const unsigned char k_png[] = {
    0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x00, 0x00, 0x0d,
    0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
    0x01, 0x03, 0x00, 0x00, 0x00, 0x25, 0xdb, 0x56, 0xca, 0x00, 0x00, 0x00,
    0x20, 0x63, 0x48, 0x52, 0x4d, 0x00, 0x00, 0x7a, 0x26, 0x00, 0x00, 0x80,
    0x84, 0x00, 0x00, 0xfa, 0x00, 0x00, 0x00, 0x80, 0xe8, 0x00, 0x00, 0x75,
    0x30, 0x00, 0x00, 0xea, 0x60, 0x00, 0x00, 0x3a, 0x98, 0x00, 0x00, 0x17,
    0x70, 0x9c, 0xba, 0x51, 0x3c, 0x00, 0x00, 0x00, 0x06, 0x50, 0x4c, 0x54,
    0x45, 0xff, 0x00, 0x00, 0xff, 0xff, 0xff, 0x41, 0x1d, 0x34, 0x11, 0x00,
    0x00, 0x00, 0x01, 0x62, 0x4b, 0x47, 0x44, 0x01, 0xff, 0x02, 0x2d, 0xde,
    0x00, 0x00, 0x00, 0x07, 0x74, 0x49, 0x4d, 0x45, 0x07, 0xea, 0x0c, 0x0b,
    0x12, 0x18, 0x38, 0xdc, 0x41, 0xaf, 0x9d, 0x00, 0x00, 0x00, 0x0a, 0x49,
    0x44, 0x41, 0x54, 0x08, 0xd7, 0x63, 0x60, 0x00, 0x00, 0x00, 0x02, 0x00,
    0x01, 0xe2, 0x21, 0xbc, 0x33, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4e,
    0x44, 0xae, 0x42, 0x60, 0x82,
};

static int failures;

static void check(int condition, const char *backend, const char *message) {
    if (condition) return;
    fprintf(stderr, "FAIL: %s: %s\n", backend, message);
    failures += 1;
}

static int write_png(const char *path) {
    FILE *file = fopen(path, "wb");
    if (!file) return 0;
    size_t written = fwrite(k_png, 1, sizeof(k_png), file);
    int ok = fclose(file) == 0;
    return ok && written == sizeof(k_png);
}

typedef struct {
    const char *label;
    int expected_caps[NAXUI_DROP_RESOURCE_COUNT];
    void (*begin)(int, int);
    void (*reset)(void);
    void (*end)(void);
    void (*rect)(int, int, int, int, int, int, int);
    void (*text)(int, int, const char *, int, int, int, int);
    int (*image)(int, int, int, int, const char *, int);
    void (*clip)(int, int, int, int);
    unsigned long (*count)(int);
    int (*capacity)(int);
    const char *(*name)(int);
} backend_t;

static void run_backend(const backend_t *backend, const char *png) {
    check(strcmp(backend->name(NAXUI_DROP_SHAPES), "shapes") == 0,
          backend->label, "shapes resource name");
    check(strcmp(backend->name(NAXUI_DROP_TEXTS), "texts") == 0,
          backend->label, "texts resource name");
    check(strcmp(backend->name(NAXUI_DROP_IMAGES), "images") == 0,
          backend->label, "images resource name");
    check(strcmp(backend->name(NAXUI_DROP_CLIPS), "clips") == 0,
          backend->label, "clips resource name");

    int caps[NAXUI_DROP_RESOURCE_COUNT];
    for (int i = 0; i < NAXUI_DROP_RESOURCE_COUNT; ++i) {
        caps[i] = backend->capacity(i);
        char message[96];
        snprintf(message, sizeof(message), "capacity for resource %d", i);
        check(caps[i] == backend->expected_caps[i], backend->label, message);
    }

    backend->begin(64, 64);
    for (int i = 0; i < caps[NAXUI_DROP_SHAPES]; ++i) {
        backend->rect(0, 0, 1, 1, 0xffffff, 255, 0);
    }
    for (int i = 0; i < 3; ++i) {
        backend->rect(0, 0, 1, 1, 0xffffff, 255, 0);
    }
    check(backend->count(NAXUI_DROP_SHAPES) == 3,
          backend->label, "shapes dropped count");
    backend->reset();

    for (int i = 0; i < caps[NAXUI_DROP_TEXTS]; ++i) {
        backend->text(0, 0, "x", 10, 0, 0xffffff, 255);
    }
    for (int i = 0; i < 2; ++i) {
        backend->text(0, 0, "x", 10, 0, 0xffffff, 255);
    }
    check(backend->count(NAXUI_DROP_TEXTS) == 2,
          backend->label, "texts dropped count");
    backend->reset();

    int images_ok = 1;
    for (int i = 0; i < caps[NAXUI_DROP_IMAGES]; ++i) {
        if (!backend->image(0, 0, 1, 1, png, 255)) images_ok = 0;
    }
    check(images_ok, backend->label, "image capacity fill");
    for (int i = 0; i < 2; ++i) {
        check(backend->image(0, 0, 1, 1, png, 255) == 0,
              backend->label, "image overflow returns false");
    }
    check(backend->count(NAXUI_DROP_IMAGES) == 2,
          backend->label, "images dropped count");
    backend->reset();

    for (int i = 0; i < caps[NAXUI_DROP_CLIPS]; ++i) {
        backend->clip(0, 0, 64, 64);
    }
    for (int i = 0; i < 2; ++i) {
        backend->clip(0, 0, 64, 64);
    }
    check(backend->count(NAXUI_DROP_CLIPS) == 2,
          backend->label, "clips dropped count");
    backend->reset();
    backend->end();

    printf("%s capacities shapes=%d texts=%d images=%d clips=%d\n",
           backend->label,
           caps[NAXUI_DROP_SHAPES], caps[NAXUI_DROP_TEXTS],
           caps[NAXUI_DROP_IMAGES], caps[NAXUI_DROP_CLIPS]);
    printf("%s drops shapes=%lu texts=%lu images=%lu clips=%lu\n",
           backend->label,
           backend->count(NAXUI_DROP_SHAPES),
           backend->count(NAXUI_DROP_TEXTS),
           backend->count(NAXUI_DROP_IMAGES),
           backend->count(NAXUI_DROP_CLIPS));
}

int main(void) {
    char png[256];
    snprintf(png, sizeof(png), "/tmp/naxui-capacity-%ld.png", (long) getpid());
    if (!write_png(png)) {
        fprintf(stderr, "FAIL: could not write %s\n", png);
        return 2;
    }

    const backend_t gl = {
        .label = "gl",
        .expected_caps = {8192, 4096, 128, 64},
        .begin = ng_test_begin_queue,
        .reset = ng_test_reset_queue,
        .end = ng_test_end_queue,
        .rect = ng_rect,
        .text = ng_text,
        .image = ng_image,
        .clip = ng_push_clip,
        .count = ng_drop_count,
        .capacity = ng_drop_capacity,
        .name = ng_drop_resource_name,
    };
    const backend_t gpu = {
        .label = "gpu",
        .expected_caps = {4096, 2048, 128, 32},
        .begin = nu_gpu_test_begin_queue,
        .reset = nu_gpu_test_reset_queue,
        .end = nu_gpu_test_end_queue,
        .rect = nu_gpu_rect,
        .text = nu_gpu_text,
        .image = nu_gpu_image,
        .clip = nu_gpu_push_clip,
        .count = nu_gpu_drop_count,
        .capacity = nu_gpu_drop_capacity,
        .name = nu_gpu_drop_resource_name,
    };

    run_backend(&gl, png);
    run_backend(&gpu, png);
    remove(png);
    return failures ? 1 : 0;
}
