#ifndef NAXUI_IMAGE_H
#define NAXUI_IMAGE_H

typedef struct {
    int width;
    int height;
    const unsigned char *rgba;
} naxui_image_t;

// Decodes a PNG/JPEG into tightly packed RGBA. The buffer belongs to a small
// process-wide FIFO cache; consume it before the next decode, because a full
// cache evicts and frees the oldest entry.
int naxui_image_decode(const char *path, naxui_image_t *out);

#endif
