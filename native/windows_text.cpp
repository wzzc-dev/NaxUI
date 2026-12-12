// DirectWrite text layout and Direct2D color-glyph drawing for the Win32 backend.
//
// The backend still owns the 32bpp top-down DIB.  This module binds an
// ID2D1DCRenderTarget to that DIB and uses IDWriteTextLayout with
// D2D1_DRAW_TEXT_OPTIONS_ENABLE_COLOR_FONT, so Segoe UI Emoji keeps its color
// instead of being flattened by GDI.  Any initialization or draw failure makes
// the caller use its existing GDI TextOutW fallback.

#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <d2d1.h>
#include <dwrite.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "windows_text.h"

#define NU_DW_FORMAT_CACHE 64

typedef HRESULT(WINAPI *PFN_D2D1CreateFactory)(
    D2D1_FACTORY_TYPE, REFIID, const D2D1_FACTORY_OPTIONS *, void **);
typedef HRESULT(WINAPI *PFN_DWriteCreateFactory)(
    DWRITE_FACTORY_TYPE, REFIID, IUnknown **);

typedef struct {
    int size;
    int bold;
    int italic;
    int wide;
    IDWriteTextFormat *format;
} nu_dw_format_t;

static int g_dw_state = -1; // -1 unknown, 0 unavailable, 1 ready
static HMODULE g_d2d1_dll;
static HMODULE g_dwrite_dll;
static ID2D1Factory *g_d2d_factory;
static IDWriteFactory *g_dwrite_factory;
static ID2D1DCRenderTarget *g_target;
static ID2D1SolidColorBrush *g_brush;
static HDC g_bound_dc;
static int g_bound_width;
static int g_bound_height;
static nu_dw_format_t g_formats[NU_DW_FORMAT_CACHE];
static int g_format_count;

static void release_interfaces(void) {
    for (int i = 0; i < g_format_count; i++) {
        if (g_formats[i].format) g_formats[i].format->Release();
    }
    g_format_count = 0;
    memset(g_formats, 0, sizeof(g_formats));
    if (g_brush) {
        g_brush->Release();
        g_brush = NULL;
    }
    if (g_target) {
        g_target->Release();
        g_target = NULL;
    }
    if (g_dwrite_factory) {
        g_dwrite_factory->Release();
        g_dwrite_factory = NULL;
    }
    if (g_d2d_factory) {
        g_d2d_factory->Release();
        g_d2d_factory = NULL;
    }
    g_bound_dc = NULL;
    g_bound_width = 0;
    g_bound_height = 0;
}

static int initialize(void) {
    if (g_dw_state >= 0) return g_dw_state;
    g_dw_state = 0;
    if (getenv("NAXUI_WINDOWS_TEXT") &&
        strcmp(getenv("NAXUI_WINDOWS_TEXT"), "gdi") == 0) {
        fprintf(stderr, "native: NAXUI_WINDOWS_TEXT=gdi selected; DirectWrite/D2D not attempted\n");
        return 0;
    }

    g_d2d1_dll = LoadLibraryW(L"d2d1.dll");
    g_dwrite_dll = LoadLibraryW(L"dwrite.dll");
    if (!g_d2d1_dll || !g_dwrite_dll) {
        fprintf(stderr,
                "native: DirectWrite/D2D color-glyph path unavailable; using GDI text fallback\n");
        return 0;
    }
    PFN_D2D1CreateFactory create_d2d =
        (PFN_D2D1CreateFactory) (void *) GetProcAddress(g_d2d1_dll,
                                                        "D2D1CreateFactory");
    PFN_DWriteCreateFactory create_dwrite =
        (PFN_DWriteCreateFactory) (void *) GetProcAddress(g_dwrite_dll,
                                                          "DWriteCreateFactory");
    if (!create_d2d || !create_dwrite) {
        fprintf(stderr,
                "native: DirectWrite/D2D factory exports unavailable; using GDI text fallback\n");
        return 0;
    }

    HRESULT hr = create_d2d(D2D1_FACTORY_TYPE_SINGLE_THREADED,
                            __uuidof(ID2D1Factory), NULL,
                            (void **) &g_d2d_factory);
    if (FAILED(hr) || !g_d2d_factory) {
        fprintf(stderr,
                "native: D2D1CreateFactory failed (hr=0x%08lx); using GDI text fallback\n",
                (unsigned long) hr);
        return 0;
    }
    hr = create_dwrite(DWRITE_FACTORY_TYPE_SHARED, __uuidof(IDWriteFactory),
                       (IUnknown **) &g_dwrite_factory);
    if (FAILED(hr) || !g_dwrite_factory) {
        fprintf(stderr,
                "native: DWriteCreateFactory failed (hr=0x%08lx); using GDI text fallback\n",
                (unsigned long) hr);
        return 0;
    }

    D2D1_RENDER_TARGET_PROPERTIES properties = D2D1::RenderTargetProperties(
        D2D1_RENDER_TARGET_TYPE_DEFAULT,
        D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM,
                          D2D1_ALPHA_MODE_PREMULTIPLIED),
        0.0f, 0.0f, D2D1_RENDER_TARGET_USAGE_GDI_COMPATIBLE);
    hr = g_d2d_factory->CreateDCRenderTarget(&properties, &g_target);
    if (FAILED(hr) || !g_target) {
        // Wine and machines without a usable hardware DC target still support
        // the software rasterizer, which keeps color-glyph text testable.
        if (g_target) {
            g_target->Release();
            g_target = NULL;
        }
        properties.type = D2D1_RENDER_TARGET_TYPE_SOFTWARE;
        hr = g_d2d_factory->CreateDCRenderTarget(&properties, &g_target);
    }
    if (FAILED(hr) || !g_target) {
        fprintf(stderr,
                "native: D2D DC render target creation failed (hr=0x%08lx); using GDI text fallback\n",
                (unsigned long) hr);
        release_interfaces();
        return 0;
    }
    hr = g_target->CreateSolidColorBrush(D2D1::ColorF(0.0f, 0.0f, 0.0f, 1.0f),
                                         &g_brush);
    if (FAILED(hr) || !g_brush) {
        fprintf(stderr,
                "native: D2D text brush creation failed (hr=0x%08lx); using GDI text fallback\n",
                (unsigned long) hr);
        release_interfaces();
        return 0;
    }
    g_dw_state = 1;
    fprintf(stderr,
            "native: Windows text path directwrite-d2d-color active "
            "(D2D1_DRAW_TEXT_OPTIONS_ENABLE_COLOR_FONT)\n");
    return 1;
}

// Weight is the CSS integer scale, which reads straight across to the
// DirectWrite one; 0 means the regular default.
static DWRITE_FONT_WEIGHT dw_weight(int weight) {
    if (weight < 100 || weight > 990) return DWRITE_FONT_WEIGHT_NORMAL;
    return (DWRITE_FONT_WEIGHT) weight;
}

static IDWriteTextFormat *format_for(int size, int weight, int italic, int wide) {
    if (size < 1) size = 14;
    if (size > 256) size = 256;
    if (weight <= 0) weight = 400;
    italic = italic ? 1 : 0;
    wide = wide ? 1 : 0;
    for (int i = 0; i < g_format_count; i++) {
        if (g_formats[i].size == size && g_formats[i].bold == weight &&
            g_formats[i].italic == italic && g_formats[i].wide == wide) {
            return g_formats[i].format;
        }
    }
    if (g_format_count >= NU_DW_FORMAT_CACHE) return NULL;
    const wchar_t *family = wide ? L"Microsoft YaHei UI" : L"Segoe UI";
    IDWriteTextFormat *format = NULL;
    HRESULT hr = g_dwrite_factory->CreateTextFormat(
        family, NULL, dw_weight(weight),
        italic ? DWRITE_FONT_STYLE_ITALIC : DWRITE_FONT_STYLE_NORMAL,
        DWRITE_FONT_STRETCH_NORMAL, (FLOAT) size, L"zh-CN", &format);
    if (FAILED(hr) || !format) return NULL;
    format->SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP);
    format->SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_NEAR);
    format->SetTextAlignment(DWRITE_TEXT_ALIGNMENT_LEADING);
    g_formats[g_format_count].size = size;
    g_formats[g_format_count].bold = weight;
    g_formats[g_format_count].italic = italic;
    g_formats[g_format_count].wide = wide;
    g_formats[g_format_count].format = format;
    g_format_count++;
    return format;
}

static IDWriteTextLayout *make_layout(const char *utf8, int size, int bold,
                                      int italic, int wide, int *out_length) {
    wchar_t wide_text[8192];
    int length = 0;
    IDWriteTextFormat *format;
    IDWriteTextLayout *layout = NULL;
    if (!utf8 || !utf8[0] || size <= 0) return NULL;
    length = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, utf8, -1,
                                 wide_text,
                                 (int) (sizeof(wide_text) / sizeof(wide_text[0])));
    if (length <= 0) {
        length = MultiByteToWideChar(
            CP_UTF8, 0, utf8, -1, wide_text,
            (int) (sizeof(wide_text) / sizeof(wide_text[0])));
    }
    if (length <= 0) return NULL;
    length -= 1;
    if (length <= 0) return NULL;
    format = format_for(size, bold, italic, wide);
    if (!format) return NULL;
    HRESULT hr = g_dwrite_factory->CreateTextLayout(
        wide_text, (UINT32) length, format, 1000000.0f, 1000000.0f, &layout);
    if (FAILED(hr) || !layout) return NULL;
    if (out_length) *out_length = length;
    return layout;
}

int nu_dw_init(void) {
    return initialize();
}

void nu_dw_shutdown(void) {
    release_interfaces();
    if (g_dwrite_dll) {
        FreeLibrary(g_dwrite_dll);
        g_dwrite_dll = NULL;
    }
    if (g_d2d1_dll) {
        FreeLibrary(g_d2d1_dll);
        g_d2d1_dll = NULL;
    }
    g_dw_state = -1;
}

const char *nu_dw_status(void) {
    if (g_dw_state == 1) return "directwrite-d2d-color";
    if (g_dw_state == 0) return "gdi-text-fallback";
    return "uninitialized";
}

int nu_dw_draw_text(HDC dc, int width, int height, int x, int y,
                    const char *utf8, int size, int bold, int italic, int wide,
                    int rgb, int alpha, int clip_left, int clip_top,
                    int clip_right, int clip_bottom) {
    if (!initialize() || !dc || width < 1 || height < 1 || !utf8 || !utf8[0]) {
        return 0;
    }
    if (alpha <= 0 || clip_right <= clip_left || clip_bottom <= clip_top) {
        return 0;
    }
    if (!g_target || !g_brush) return 0;
    int diag = nu_diag_enabled();
    if (diag) {
        BITMAP bitmap;
        HBITMAP selected = (HBITMAP) GetCurrentObject(dc, OBJ_BITMAP);
        memset(&bitmap, 0, sizeof(bitmap));
        if (selected) GetObjectW(selected, (int) sizeof(bitmap), &bitmap);
        fprintf(stderr,
                "[d2d] begin dc=%p snapshot_dc=%d bitmap=%dx%d "
                "target=%dx%d clip=%d,%d..%d,%d snapshot_nonpaper=%d\n",
                (void *) dc, nu_diag_is_snapshot_dc(dc),
                (int) bitmap.bmWidth, (int) bitmap.bmHeight,
                width, height, clip_left, clip_top, clip_right, clip_bottom,
                nu_diag_snapshot_nonpaper());
    }
    if (nu_diag_is_snapshot_dc(dc)) {
        fprintf(stderr,
                "native: refusing to bind D2D to the snapshot DIB; "
                "using GDI text fallback\n");
        return 0;
    }

    if (g_bound_dc != dc || g_bound_width != width || g_bound_height != height) {
        RECT rect;
        rect.left = 0;
        rect.top = 0;
        rect.right = width;
        rect.bottom = height;
        if (FAILED(g_target->BindDC(dc, &rect))) return 0;
        g_bound_dc = dc;
        g_bound_width = width;
        g_bound_height = height;
    }

    IDWriteTextLayout *layout = make_layout(utf8, size, bold, italic, wide, NULL);
    if (!layout) return 0;
    D2D1_COLOR_F color = D2D1::ColorF(
        ((rgb >> 16) & 0xff) / 255.0f,
        ((rgb >> 8) & 0xff) / 255.0f,
        (rgb & 0xff) / 255.0f, alpha / 255.0f);

    HRESULT hr = S_OK;
    g_target->BeginDraw();
    g_target->SetTransform(D2D1::Matrix3x2F::Identity());
    // The caller reuses one scratch DIB for every text run. Direct2D keeps
    // its own surface contents, so clearing the DIB bits is not enough to
    // remove the previous glyphs from this render target.
    g_target->Clear(D2D1::ColorF(0.0f, 0.0f, 0.0f, 0.0f));
    g_target->SetTextAntialiasMode(D2D1_TEXT_ANTIALIAS_MODE_GRAYSCALE);
    g_brush->SetColor(color);
    {
        g_target->PushAxisAlignedClip(
            D2D1::RectF((FLOAT) clip_left, (FLOAT) clip_top,
                        (FLOAT) clip_right, (FLOAT) clip_bottom),
            D2D1_ANTIALIAS_MODE_ALIASED);
        D2D1_POINT_2F origin = {(FLOAT) x, (FLOAT) y};
        g_target->DrawTextLayout(origin, layout, g_brush,
                                 D2D1_DRAW_TEXT_OPTIONS_ENABLE_COLOR_FONT);
        g_target->PopAxisAlignedClip();
    }
    hr = g_target->EndDraw();
    if (diag) {
        fprintf(stderr,
                "[d2d] end hr=0x%08lx snapshot_nonpaper=%d center=%06x\n",
                (unsigned long) hr, nu_diag_snapshot_nonpaper(),
                nu_diag_snapshot_pixel(320, 280));
    }
    layout->Release();
    return SUCCEEDED(hr) ? 1 : 0;
}

int nu_dw_text_metrics(const char *utf8, int size, int bold, int italic,
                       int wide, int *out_width, int *out_ascent,
                       int *out_descent) {
    if (!initialize() || !utf8 || !utf8[0] || size <= 0) return 0;
    IDWriteTextLayout *layout = make_layout(utf8, size, bold, italic, wide, NULL);
    if (!layout) return 0;

    DWRITE_TEXT_METRICS text_metrics;
    DWRITE_LINE_METRICS line_metrics[4];
    UINT32 line_count = 0;
    HRESULT hr = layout->GetMetrics(&text_metrics);
    if (FAILED(hr)) {
        layout->Release();
        return 0;
    }
    hr = layout->GetLineMetrics(line_metrics, 4, &line_count);
    if (FAILED(hr) || line_count == 0) {
        layout->Release();
        return 0;
    }
    int width_value = (int) ceilf(text_metrics.widthIncludingTrailingWhitespace);
    int ascent = (int) ceilf(line_metrics[0].baseline);
    int descent = (int) ceilf(line_metrics[0].height - line_metrics[0].baseline);
    if (width_value < 0) width_value = 0;
    if (ascent < 0) ascent = 0;
    if (descent < 0) descent = 0;
    if (out_width) *out_width = width_value;
    if (out_ascent) *out_ascent = ascent;
    if (out_descent) *out_descent = descent;
    layout->Release();
    return 1;
}

// The cap box is a property of the font, not of the string, so this resolves
// the family the layout uses (the same one format_for asks for) and scales its
// cap design units by the requested size. It returns 0 when DirectWrite is
// unavailable or the family has no cap metric; callers then keep the line box.
int nu_dw_cap_height(int size, int bold, int italic, int wide, int *out_cap) {
    IDWriteFontCollection *collection = NULL;
    IDWriteFontFamily *family = NULL;
    IDWriteFont *font = NULL;
    const wchar_t *name;
    UINT32 family_index = 0;
    BOOL exists = FALSE;
    UINT32 count = 0;
    UINT32 best = 0;
    UINT32 best_diff = 0xffffffffu;
    DWRITE_FONT_WEIGHT target;
    DWRITE_FONT_METRICS metrics;
    double cap;
    (void) italic;
    if (!out_cap || size <= 0 || !initialize()) return 0;
    name = wide ? L"Microsoft YaHei UI" : L"Segoe UI";
    if (FAILED(g_dwrite_factory->GetSystemFontCollection(&collection, FALSE)) ||
        !collection) {
        return 0;
    }
    if (FAILED(collection->FindFamilyName(name, &family_index, &exists)) || !exists) {
        collection->Release();
        return 0;
    }
    if (FAILED(collection->GetFontFamily(family_index, &family)) || !family) {
        collection->Release();
        return 0;
    }
    // Pick the face nearest the requested weight instead of assuming the
    // family orders bold before normal.
    target = dw_weight(bold);
    count = family->GetFontCount();
    for (UINT32 i = 0; i < count; i++) {
        IDWriteFont *candidate = NULL;
        DWRITE_FONT_WEIGHT weight;
        UINT32 diff;
        if (FAILED(family->GetFont(i, &candidate)) || !candidate) continue;
        weight = candidate->GetWeight();
        diff = weight > target ? weight - target : target - weight;
        if (diff < best_diff) {
            best_diff = diff;
            best = i;
        }
        candidate->Release();
    }
    if (FAILED(family->GetFont(best, &font)) || !font) {
        family->Release();
        collection->Release();
        return 0;
    }
    font->GetMetrics(&metrics);
    font->Release();
    family->Release();
    collection->Release();
    if (metrics.designUnitsPerEm == 0 || metrics.capHeight == 0) return 0;
    cap = (double) metrics.capHeight * (double) size /
          (double) metrics.designUnitsPerEm;
    *out_cap = (int) (cap + 0.5);
    return *out_cap > 0 ? 1 : 0;
}
