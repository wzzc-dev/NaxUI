#include "image.h"

#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define STB_IMAGE_IMPLEMENTATION
#define STBI_ONLY_PNG
#define STBI_ONLY_JPEG
#define STBI_NO_HDR
#define STBI_NO_LINEAR
#define STBI_NO_GIF
#define STBI_NO_PSD
#define STBI_NO_PIC
#define STBI_NO_PNM
#define STBI_NO_THREAD_LOCALS
#include "../third_party/stb_image.h"

#define NAXUI_IMAGE_CACHE 8
#define NAXUI_IMAGE_PATH 512

typedef struct {
    char path[NAXUI_IMAGE_PATH];
    unsigned char *rgba;
    int width;
    int height;
} naxui_image_cache_t;

static naxui_image_cache_t g_cache[NAXUI_IMAGE_CACHE];
static int g_cache_count;
static int g_cache_next;

static void image_cache_store(const char *path, unsigned char *pixels,
                              int width, int height) {
    naxui_image_cache_t *entry;
    if (g_cache_count < NAXUI_IMAGE_CACHE) {
        entry = &g_cache[g_cache_count++];
    } else {
        entry = &g_cache[g_cache_next];
        g_cache_next = (g_cache_next + 1) % NAXUI_IMAGE_CACHE;
        free(entry->rgba);
    }
    snprintf(entry->path, sizeof(entry->path), "%s", path);
    entry->rgba = pixels;
    entry->width = width;
    entry->height = height;
}

int naxui_image_decode(const char *path, naxui_image_t *out) {
    int width = 0;
    int height = 0;
    int channels = 0;
    unsigned char *pixels;

    if (!out) return 0;
    out->width = 0;
    out->height = 0;
    out->rgba = NULL;
    if (!path || !path[0] || strlen(path) >= NAXUI_IMAGE_PATH) return 0;

    for (int i = 0; i < g_cache_count; ++i) {
        if (strcmp(g_cache[i].path, path) == 0) {
            out->width = g_cache[i].width;
            out->height = g_cache[i].height;
            out->rgba = g_cache[i].rgba;
            return 1;
        }
    }

    pixels = stbi_load(path, &width, &height, &channels, 4);
    if (!pixels || width < 1 || height < 1) {
        stbi_image_free(pixels);
        return 0;
    }

    image_cache_store(path, pixels, width, height);
    out->width = width;
    out->height = height;
    out->rgba = pixels;
    return 1;
}

int naxui_image_decode_memory(const unsigned char *data, size_t length,
                              naxui_image_t *out) {
    int width = 0;
    int height = 0;
    int channels = 0;
    unsigned char *pixels;

    if (!out) return 0;
    out->width = 0;
    out->height = 0;
    out->rgba = NULL;
    if (!data || length == 0 || length > (size_t) INT_MAX) return 0;

    pixels = stbi_load_from_memory(data, (int) length, &width, &height,
                                   &channels, 4);
    if (!pixels || width < 1 || height < 1) {
        stbi_image_free(pixels);
        return 0;
    }
    out->width = width;
    out->height = height;
    out->rgba = pixels;
    return 1;
}

void naxui_image_decode_memory_free(naxui_image_t *image) {
    if (!image) return;
    stbi_image_free((void *) image->rgba);
    image->rgba = NULL;
    image->width = 0;
    image->height = 0;
}
