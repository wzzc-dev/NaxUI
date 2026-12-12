#ifndef NAXUI_IMAGE_H
#define NAXUI_IMAGE_H

#include <stddef.h>

typedef struct {
    int width;
    int height;
    const unsigned char *rgba;
} naxui_image_t;

// Decodes a PNG/JPEG into tightly packed RGBA. The buffer belongs to a small
// process-wide FIFO cache; consume it before the next decode, because a full
// cache evicts and frees the oldest entry.
int naxui_image_decode(const char *path, naxui_image_t *out);

// Decodes an in-memory PNG/JPEG through the same STB configuration as
// naxui_image_decode(). These pixels are not owned by the path cache; release
// them with naxui_image_decode_memory_free(). Fuzz harnesses use this entry
// point so malformed bytes exercise the production decoder.
int naxui_image_decode_memory(const unsigned char *data, size_t length,
                              naxui_image_t *out);
void naxui_image_decode_memory_free(naxui_image_t *image);

#endif
