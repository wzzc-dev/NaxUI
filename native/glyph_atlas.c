// Dependency-free glyph atlas packing and cache.

#include "glyph_atlas.h"

#include <stdlib.h>
#include <string.h>

#define NU_GLYPH_ATLAS_INITIAL_SLOTS 1024

typedef struct {
    uint64_t key;
    nu_glyph_atlas_entry_t entry;
    int used;
} nu_glyph_atlas_slot_t;

struct nu_glyph_atlas {
    int width;
    int height;
    int max_size;
    int scale;
    unsigned char *pixels;
    nu_glyph_atlas_slot_t *slots;
    int slot_count;
    int glyph_count;
    int used_pixels;
    int cursor_x;
    int cursor_y;
    int shelf_height;
    int dirty_x;
    int dirty_y;
    int dirty_right;
    int dirty_bottom;
    int dirty_full;
    int rebuild_count;
};

static uint64_t nu_atlas_hash(uint64_t key) {
    key ^= key >> 30;
    key *= 0xbf58476d1ce4e5b9ULL;
    key ^= key >> 27;
    key *= 0x94d049bb133111ebULL;
    key ^= key >> 31;
    return key;
}

static int nu_atlas_resize_slots(nu_glyph_atlas_t *atlas, int capacity) {
    nu_glyph_atlas_slot_t *slots;
    int i;
    if (!atlas || capacity < NU_GLYPH_ATLAS_INITIAL_SLOTS) return 0;
    slots = (nu_glyph_atlas_slot_t *) calloc((size_t) capacity,
                                             sizeof(*slots));
    if (!slots) return 0;
    for (i = 0; i < atlas->slot_count; i++) {
        int slot;
        if (!atlas->slots[i].used) continue;
        slot = (int) (nu_atlas_hash(atlas->slots[i].key) &
                      (uint64_t) (capacity - 1));
        while (slots[slot].used) slot = (slot + 1) & (capacity - 1);
        slots[slot] = atlas->slots[i];
    }
    free(atlas->slots);
    atlas->slots = slots;
    atlas->slot_count = capacity;
    return 1;
}

static nu_glyph_atlas_slot_t *nu_atlas_find(nu_glyph_atlas_t *atlas,
                                            uint64_t key) {
    int slot;
    if (!atlas || !atlas->slots || atlas->slot_count == 0) return NULL;
    slot = (int) (nu_atlas_hash(key) & (uint64_t) (atlas->slot_count - 1));
    while (atlas->slots[slot].used) {
        if (atlas->slots[slot].key == key) return &atlas->slots[slot];
        slot = (slot + 1) & (atlas->slot_count - 1);
    }
    return NULL;
}

static int nu_atlas_insert(nu_glyph_atlas_t *atlas, uint64_t key,
                           const nu_glyph_atlas_entry_t *entry) {
    int slot;
    if ((atlas->glyph_count + 1) * 10 >= atlas->slot_count * 7) {
        if (!nu_atlas_resize_slots(atlas, atlas->slot_count * 2)) return 0;
    }
    slot = (int) (nu_atlas_hash(key) & (uint64_t) (atlas->slot_count - 1));
    while (atlas->slots[slot].used) slot = (slot + 1) & (atlas->slot_count - 1);
    atlas->slots[slot].key = key;
    atlas->slots[slot].entry = *entry;
    atlas->slots[slot].used = 1;
    atlas->glyph_count++;
    atlas->used_pixels += entry->width * entry->height;
    return 1;
}

static void nu_atlas_mark_dirty(nu_glyph_atlas_t *atlas, int x, int y,
                                int width, int height) {
    int right = x + width;
    int bottom = y + height;
    if (atlas->dirty_right <= atlas->dirty_x ||
        atlas->dirty_bottom <= atlas->dirty_y) {
        atlas->dirty_x = x;
        atlas->dirty_y = y;
        atlas->dirty_right = right;
        atlas->dirty_bottom = bottom;
        return;
    }
    if (x < atlas->dirty_x) atlas->dirty_x = x;
    if (y < atlas->dirty_y) atlas->dirty_y = y;
    if (right > atlas->dirty_right) atlas->dirty_right = right;
    if (bottom > atlas->dirty_bottom) atlas->dirty_bottom = bottom;
}

nu_glyph_atlas_t *nu_glyph_atlas_create(int width, int height, int max_size,
                                        int scale) {
    nu_glyph_atlas_t *atlas;
    if (width < 16) width = 16;
    if (height < 16) height = 16;
    if (max_size < width) max_size = width;
    if (max_size < height) max_size = height;
    if (scale < 1) scale = 1;
    atlas = (nu_glyph_atlas_t *) calloc(1, sizeof(*atlas));
    if (!atlas) return NULL;
    atlas->width = width;
    atlas->height = height;
    atlas->max_size = max_size;
    atlas->scale = scale;
    atlas->pixels = (unsigned char *) calloc((size_t) width * height, 1);
    if (!atlas->pixels ||
        !nu_atlas_resize_slots(atlas, NU_GLYPH_ATLAS_INITIAL_SLOTS)) {
        nu_glyph_atlas_destroy(atlas);
        return NULL;
    }
    atlas->dirty_full = 1;
    return atlas;
}

void nu_glyph_atlas_destroy(nu_glyph_atlas_t *atlas) {
    if (!atlas) return;
    free(atlas->pixels);
    free(atlas->slots);
    free(atlas);
}

void nu_glyph_atlas_reset(nu_glyph_atlas_t *atlas) {
    if (!atlas) return;
    if (atlas->pixels)
        memset(atlas->pixels, 0, (size_t) atlas->width * atlas->height);
    if (atlas->slots)
        memset(atlas->slots, 0,
               (size_t) atlas->slot_count * sizeof(*atlas->slots));
    atlas->glyph_count = 0;
    atlas->used_pixels = 0;
    atlas->cursor_x = 0;
    atlas->cursor_y = 0;
    atlas->shelf_height = 0;
    atlas->dirty_full = 1;
    atlas->rebuild_count++;
}

int nu_glyph_atlas_grow(nu_glyph_atlas_t *atlas) {
    int next_width;
    int next_height;
    unsigned char *pixels;
    int row;
    if (!atlas) return 0;
    next_width = atlas->width * 2;
    next_height = atlas->height * 2;
    if (next_width > atlas->max_size) next_width = atlas->max_size;
    if (next_height > atlas->max_size) next_height = atlas->max_size;
    if (next_width == atlas->width && next_height == atlas->height) return 0;
    pixels = (unsigned char *) calloc((size_t) next_width * next_height, 1);
    if (!pixels) return 0;
    for (row = 0; row < atlas->height; row++) {
        memcpy(pixels + (size_t) row * next_width,
               atlas->pixels + (size_t) row * atlas->width,
               (size_t) atlas->width);
    }
    free(atlas->pixels);
    atlas->pixels = pixels;
    atlas->width = next_width;
    atlas->height = next_height;
    atlas->dirty_full = 1;
    atlas->rebuild_count++;
    return 1;
}

int nu_glyph_atlas_ensure(nu_glyph_atlas_t *atlas, uint64_t key, void *user,
                          nu_glyph_atlas_rasterize_fn rasterize,
                          nu_glyph_atlas_entry_t *out) {
    nu_glyph_atlas_slot_t *slot;
    nu_glyph_atlas_entry_t entry;
    unsigned char *pixels = NULL;
    int width = 0;
    int height = 0;
    float quad_x = 0;
    float quad_y = 0;
    float quad_width = 0;
    float quad_height = 0;
    int x;
    int y;
    if (!atlas || !rasterize || !out) return 0;
    slot = nu_atlas_find(atlas, key);
    if (slot) {
        *out = slot->entry;
        return 1;
    }
    if (!rasterize(user, atlas->scale, &pixels, &width, &height, &quad_x,
                   &quad_y, &quad_width, &quad_height)) {
        free(pixels);
        return 0;
    }
    if (!pixels || width < 1 || height < 1 || width > atlas->width ||
        height > atlas->height) {
        free(pixels);
        return 0;
    }
    x = atlas->cursor_x;
    y = atlas->cursor_y;
    if (x + width > atlas->width) {
        x = 0;
        y = atlas->cursor_y + atlas->shelf_height;
    }
    if (y + height > atlas->height) {
        free(pixels);
        return 0;
    }
    entry.x = x;
    entry.y = y;
    entry.width = width;
    entry.height = height;
    entry.quad_x = quad_x;
    entry.quad_y = quad_y;
    entry.quad_width = quad_width;
    entry.quad_height = quad_height;
    if (!nu_atlas_insert(atlas, key, &entry)) {
        free(pixels);
        return 0;
    }
    {
        int row;
        for (row = 0; row < height; row++) {
            memcpy(atlas->pixels + (size_t) (y + row) * atlas->width + x,
                   pixels + (size_t) row * width, (size_t) width);
        }
    }
    free(pixels);
    if (x == 0 && y >= atlas->cursor_y + atlas->shelf_height) {
        atlas->cursor_x = width;
        atlas->cursor_y = y;
        atlas->shelf_height = height;
    } else {
        atlas->cursor_x = x + width;
        if (height > atlas->shelf_height) atlas->shelf_height = height;
    }
    nu_atlas_mark_dirty(atlas, x, y, width, height);
    *out = entry;
    return 1;
}

void nu_glyph_atlas_take_dirty(nu_glyph_atlas_t *atlas, int *x, int *y,
                               int *width, int *height) {
    if (!atlas) {
        if (x) *x = 0;
        if (y) *y = 0;
        if (width) *width = 0;
        if (height) *height = 0;
        return;
    }
    if (atlas->dirty_full) {
        if (x) *x = 0;
        if (y) *y = 0;
        if (width) *width = atlas->width;
        if (height) *height = atlas->height;
    } else if (atlas->dirty_right <= atlas->dirty_x ||
               atlas->dirty_bottom <= atlas->dirty_y) {
        if (x) *x = 0;
        if (y) *y = 0;
        if (width) *width = 0;
        if (height) *height = 0;
    } else {
        if (x) *x = atlas->dirty_x;
        if (y) *y = atlas->dirty_y;
        if (width) *width = atlas->dirty_right - atlas->dirty_x;
        if (height) *height = atlas->dirty_bottom - atlas->dirty_y;
    }
    atlas->dirty_full = 0;
    atlas->dirty_x = 0;
    atlas->dirty_y = 0;
    atlas->dirty_right = 0;
    atlas->dirty_bottom = 0;
}

int nu_glyph_atlas_width(const nu_glyph_atlas_t *atlas) {
    return atlas ? atlas->width : 0;
}

int nu_glyph_atlas_height(const nu_glyph_atlas_t *atlas) {
    return atlas ? atlas->height : 0;
}

int nu_glyph_atlas_scale(const nu_glyph_atlas_t *atlas) {
    return atlas ? atlas->scale : 0;
}

int nu_glyph_atlas_glyph_count(const nu_glyph_atlas_t *atlas) {
    return atlas ? atlas->glyph_count : 0;
}

int nu_glyph_atlas_used_pixels(const nu_glyph_atlas_t *atlas) {
    return atlas ? atlas->used_pixels : 0;
}

int nu_glyph_atlas_rebuild_count(const nu_glyph_atlas_t *atlas) {
    return atlas ? atlas->rebuild_count : 0;
}

const unsigned char *nu_glyph_atlas_pixels(const nu_glyph_atlas_t *atlas) {
    return atlas ? atlas->pixels : NULL;
}
