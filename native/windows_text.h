#ifndef NAXUI_WINDOWS_TEXT_H
#define NAXUI_WINDOWS_TEXT_H

#include <windows.h>

#ifdef __cplusplus
extern "C" {
#endif

int nu_dw_init(void);
void nu_dw_shutdown(void);
const char *nu_dw_status(void);

int nu_diag_enabled(void);
int nu_diag_is_snapshot_dc(HDC dc);
int nu_diag_snapshot_nonpaper(void);
int nu_diag_snapshot_pixel(int x, int y);

int nu_dw_draw_text(HDC dc, int width, int height, int x, int y,
                    const char *utf8, int size, int bold, int italic, int wide,
                    int rgb, int alpha, int clip_left, int clip_top,
                    int clip_right, int clip_bottom);

int nu_dw_text_metrics(const char *utf8, int size, int bold, int italic,
                       int wide, int *out_width, int *out_ascent,
                       int *out_descent);

int nu_dw_cap_height(int size, int bold, int italic, int wide, int *out_cap);

#ifdef __cplusplus
}
#endif

#endif
