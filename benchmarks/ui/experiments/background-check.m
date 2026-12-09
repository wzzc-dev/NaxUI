#include "../../../native/macos.m"
#include <assert.h>

static const CGRect cell_clip = {{12, 8}, {64, 52}};
static const CGRect cell_bounds = {{8, 4}, {54, 38}};
static const int grid_colors[] = {
    0x345678, 0x56789a, 0x789abc, 0x9abcde, 0xbcdef0, 0xdef012,
};

static void compare_background_pixels(nu_surface_t *expected) {
    size_t width = CGBitmapContextGetWidth(expected->ctx);
    size_t height = CGBitmapContextGetHeight(expected->ctx);
    size_t stride = CGBitmapContextGetBytesPerRow(expected->ctx);
    size_t bytes = height * stride;
    const void *reference = CGBitmapContextGetData(expected->ctx);
    assert(memcmp(reference, CGBitmapContextGetData(g_back.ctx), bytes) == 0);
    void *texture_pixels = malloc(bytes);
    assert(texture_pixels);
    [g_mtl_texture getBytes:texture_pixels bytesPerRow:stride
                 fromRegion:MTLRegionMake2D(0, 0, width, height) mipmapLevel:0];
    assert(memcmp(reference, texture_pixels, bytes) == 0);
    free(texture_pixels);
}

static void check_frame(nu_surface_t *expected, int cell_color, int overlay_x) {
    CGRect full = nui_full_clip(expected);
    CGRect overlay = CGRectMake(overlay_x, 32, 42, 32);
    nu_clear(expected->logical_width, expected->logical_height, 0x102030);
    nu_push_clip((int)cell_clip.origin.x, (int)cell_clip.origin.y,
                 (int)cell_clip.size.width, (int)cell_clip.size.height);
    nu_rect((int)cell_bounds.origin.x, (int)cell_bounds.origin.y,
            (int)cell_bounds.size.width, (int)cell_bounds.size.height,
            cell_color, 255, 0);
    nu_pop_clip();
    nu_rect(overlay_x, 32, 42, 32, 0x879abc, 180, 7);
    nu_present();
    assert(g_present_backend == NU_PRESENT_METAL);

    nui_fill_background(expected, 0x102030);
    nui_draw_background_rect(expected->ctx,
                             (nu_background_rect_t){cell_bounds, cell_clip, cell_color, 255, 0});
    nui_draw_background_rect(expected->ctx,
                             (nu_background_rect_t){overlay, full, 0x879abc, 180, 7});
    compare_background_pixels(expected);
}

static void check_grid_frame(nu_surface_t *expected, int frame) {
    nu_clear(800, 600, 0xfafafa);
    for (int index = 0; index < 600; index++) {
        int color = grid_colors[(index + frame) % 6];
        nu_rect((index % 20) * 40, (index / 20) * 20, 40, 20,
                color, 255, 0);
    }
    nu_present();
    assert(g_present_backend == NU_PRESENT_METAL);

    nui_fill_background(expected, 0xfafafa);
    for (int index = 0; index < 600; index++) {
        CGRect rect = CGRectMake((index % 20) * 40, (index / 20) * 20, 40, 20);
        nui_draw_background_rect(expected->ctx,
            (nu_background_rect_t){rect, nui_full_clip(expected),
                                   grid_colors[(index + frame) % 6], 255, 0});
    }
    compare_background_pixels(expected);
}

int main(void) {
    @autoreleasepool {
        assert(nu_open(800, 600, "NaxUI background probe"));
        nu_surface_t expected = {0};
        assert(nui_surface_alloc(&expected, nu_window_width(0),
                                 nu_window_height(0), g_pixel_scale));
        check_frame(&expected, 0xced1af, 100);
        check_frame(&expected, 0xfd9644, 100);
        check_frame(&expected, 0xfd9644, 100);
        check_frame(&expected, 0xfd9644, 40);
        check_frame(&expected, 0xced1af, 40);
        assert(nui_surface_alloc(&expected, 800, 600, g_pixel_scale));
        check_grid_frame(&expected, 0);
        check_grid_frame(&expected, 1);
        check_grid_frame(&expected, 2);
        nui_surface_free(&expected);
        nu_close();
        puts("Full Core Graphics raster and Metal background agree on eight "
             "frames, including repeated, clipped, and 600-cell backgrounds.");
    }
    return 0;
}
