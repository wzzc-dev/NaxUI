// Glyph atlas packing shared by native text renderers.
//
// The atlas owns a single-channel coverage bitmap. Backends rasterize one
// glyph at a time through nu_glyph_atlas_rasterize_fn; this module handles
// cache lookup, shelf packing, bounded growth and overflow recovery.

#ifndef NAXUI_GLYPH_ATLAS_H
#define NAXUI_GLYPH_ATLAS_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    int x;
    int y;
    int width;
    int height;
    float quad_x;
    float quad_y;
    float quad_width;
    float quad_height;
} nu_glyph_atlas_entry_t;

// Return a top-down alpha coverage bitmap. quad_* describe the bitmap's
// placement relative to the glyph baseline in physical pixels, with positive
// y pointing down. The atlas copies pixels and frees the returned buffer.
typedef int (*nu_glyph_atlas_rasterize_fn)(
    void *user, int scale, unsigned char **pixels, int *width, int *height,
    float *quad_x, float *quad_y, float *quad_width, float *quad_height);

typedef struct nu_glyph_atlas nu_glyph_atlas_t;

nu_glyph_atlas_t *nu_glyph_atlas_create(int width, int height, int max_size,
                                        int scale);
void nu_glyph_atlas_destroy(nu_glyph_atlas_t *atlas);

// Returns 1 on cache hit or successful insertion, 0 when the atlas is full or
// rasterization fails. A full atlas is left unchanged; callers can grow,
// reset and replay the current frame.
int nu_glyph_atlas_ensure(nu_glyph_atlas_t *atlas, uint64_t key, void *user,
                          nu_glyph_atlas_rasterize_fn rasterize,
                          nu_glyph_atlas_entry_t *out);

// Grow by doubling while preserving existing placements. Returns 0 at the
// configured maximum size or on allocation failure.
int nu_glyph_atlas_grow(nu_glyph_atlas_t *atlas);
void nu_glyph_atlas_reset(nu_glyph_atlas_t *atlas);

// Consume the dirty pixel rectangle since the last call. Full rebuilds are
// reported as the whole atlas.
void nu_glyph_atlas_take_dirty(nu_glyph_atlas_t *atlas, int *x, int *y,
                               int *width, int *height);

int nu_glyph_atlas_width(const nu_glyph_atlas_t *atlas);
int nu_glyph_atlas_height(const nu_glyph_atlas_t *atlas);
int nu_glyph_atlas_scale(const nu_glyph_atlas_t *atlas);
int nu_glyph_atlas_glyph_count(const nu_glyph_atlas_t *atlas);
int nu_glyph_atlas_used_pixels(const nu_glyph_atlas_t *atlas);
int nu_glyph_atlas_rebuild_count(const nu_glyph_atlas_t *atlas);
const unsigned char *nu_glyph_atlas_pixels(const nu_glyph_atlas_t *atlas);

#ifdef __cplusplus
}
#endif

#endif
