// Native Windows backend for NaxUI.
//
// This is a real Win32 window backend, not a descriptor: it registers a window
// class, owns a genuine message loop, paints into a 32-bit top-down DIB and
// presents it with GDI.  The shared Nax node tree is still painted by
// core/paint.n; this file only implements the nu_* primitive boundary.
//
// Rendering path: GDI text plus software alpha-blended rectangles/lines into a
// DIB section.  It is intentionally a conservative first Windows path: no
// D3D11 device, no WSL, no cross-compiled Linux binary is used here.

#define _CRT_SECURE_NO_WARNINGS
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define NU_EVENT_MAX_TEXT 1024
#define NU_EVENT_QUEUE 64
#define NU_CLIP_MAX 32
#define NU_FONT_CACHE 64

#ifndef GET_X_LPARAM
#define GET_X_LPARAM(lp) ((int) (short) LOWORD(lp))
#define GET_Y_LPARAM(lp) ((int) (short) HIWORD(lp))
#endif

// Nax's linker can pull in crtbegin-like objects on some hosts; keep the
// portable symbol available for those archives.
void *__dso_handle = 0;

typedef struct {
    HDC dc;
    HBITMAP bitmap;
    HGDIOBJ previous;
    void *bits;
    int width;
    int height;
} nu_dib_t;

typedef struct {
    int code;
    int x;
    int y;
    int key;
    int scroll;
    int width;
    int height;
    int shift;
    int ctrl;
    int alt;
    char text[NU_EVENT_MAX_TEXT];
} nu_event_t;

typedef struct {
    int size;
    int bold;
    int wide;
    HFONT font;
} nu_font_t;

static HWND g_hwnd;
static int g_win_w;
static int g_win_h;
static int g_snapshot;
static nu_dib_t g_back;
static nu_dib_t g_snap;

void nu_close(void);

static nu_event_t g_queue[NU_EVENT_QUEUE];
static int g_queue_head;
static int g_queue_tail;
static int g_queue_count;
static nu_event_t g_current;

static RECT g_clip[NU_CLIP_MAX];
static int g_clip_depth;

static nu_font_t g_fonts[NU_FONT_CACHE];
static int g_font_count;
static HDC g_metrics_dc;
static HBITMAP g_metrics_bitmap;
static HGDIOBJ g_metrics_previous;

static char g_a11y_json[8192];
static int g_preedit_active;
static char g_preedit_text[512];
static int g_preedit_caret;

static wchar_t g_pending_high_surrogate;
static int g_has_pending_high_surrogate;

static int rect_width(const RECT *r) {
    return (int) (r->right - r->left);
}

static int rect_height(const RECT *r) {
    return (int) (r->bottom - r->top);
}

static void dib_free(nu_dib_t *dib) {
    if (dib->dc) {
        if (dib->previous) SelectObject(dib->dc, dib->previous);
        DeleteDC(dib->dc);
    }
    if (dib->bitmap) DeleteObject(dib->bitmap);
    memset(dib, 0, sizeof(*dib));
}

static int dib_resize(nu_dib_t *dib, int width, int height) {
    if (width < 1 || height < 1) {
        dib_free(dib);
        return 0;
    }
    if (dib->dc && dib->width == width && dib->height == height) return 1;

    dib_free(dib);
    dib->dc = CreateCompatibleDC(NULL);
    if (!dib->dc) return 0;

    BITMAPINFO info;
    memset(&info, 0, sizeof(info));
    info.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
    info.bmiHeader.biWidth = width;
    info.bmiHeader.biHeight = -height; // top-down
    info.bmiHeader.biPlanes = 1;
    info.bmiHeader.biBitCount = 32;
    info.bmiHeader.biCompression = BI_RGB;

    dib->bitmap = CreateDIBSection(dib->dc, &info, DIB_RGB_COLORS,
                                   &dib->bits, NULL, 0);
    if (!dib->bitmap || !dib->bits) {
        dib_free(dib);
        return 0;
    }
    dib->previous = SelectObject(dib->dc, dib->bitmap);
    dib->width = width;
    dib->height = height;
    memset(dib->bits, 0, (size_t) width * (size_t) height * 4U);
    return 1;
}

static nu_dib_t *active_dib(void) {
    if (g_snapshot) return &g_snap;
    return &g_back;
}

static RECT full_clip(const nu_dib_t *dib) {
    RECT r;
    r.left = 0;
    r.top = 0;
    r.right = dib ? dib->width : 0;
    r.bottom = dib ? dib->height : 0;
    return r;
}

static RECT current_clip(void) {
    nu_dib_t *dib = active_dib();
    if (g_clip_depth > 0) return g_clip[g_clip_depth - 1];
    return full_clip(dib);
}

static RECT intersect_rect(RECT a, RECT b) {
    RECT out;
    out.left = a.left > b.left ? a.left : b.left;
    out.top = a.top > b.top ? a.top : b.top;
    out.right = a.right < b.right ? a.right : b.right;
    out.bottom = a.bottom < b.bottom ? a.bottom : b.bottom;
    if (out.right < out.left) out.right = out.left;
    if (out.bottom < out.top) out.bottom = out.top;
    return out;
}

static void clip_reset(void) {
    g_clip_depth = 0;
}

static void blend_pixel(int x, int y, int r, int g, int b, int a) {
    nu_dib_t *dib = active_dib();
    RECT clip;
    if (!dib || !dib->bits) return;
    if (a <= 0) return;
    if (a > 255) a = 255;
    clip = current_clip();
    if (x < clip.left || y < clip.top || x >= clip.right || y >= clip.bottom)
        return;
    if (x < 0 || y < 0 || x >= dib->width || y >= dib->height) return;
    uint8_t *p = (uint8_t *) dib->bits +
                 (size_t) y * (size_t) dib->width * 4U +
                 (size_t) x * 4U;
    if (a == 255) {
        p[0] = (uint8_t) b;
        p[1] = (uint8_t) g;
        p[2] = (uint8_t) r;
        p[3] = 255;
        return;
    }
    p[0] = (uint8_t) ((b * a + p[0] * (255 - a)) / 255);
    p[1] = (uint8_t) ((g * a + p[1] * (255 - a)) / 255);
    p[2] = (uint8_t) ((r * a + p[2] * (255 - a)) / 255);
    p[3] = 255;
}

static int inside_round_rect(double px, double py, double x, double y,
                             double w, double h, double radius) {
    double cx;
    double cy;
    double dx;
    double dy;
    if (px < x || py < y || px >= x + w || py >= y + h) return 0;
    if (radius <= 0.0 || w <= 0.0 || h <= 0.0) return 1;
    if (radius > w * 0.5) radius = w * 0.5;
    if (radius > h * 0.5) radius = h * 0.5;
    if (px < x + radius) {
        cx = x + radius;
    } else if (px > x + w - radius) {
        cx = x + w - radius;
    } else {
        return 1;
    }
    if (py < y + radius) {
        cy = y + radius;
    } else if (py > y + h - radius) {
        cy = y + h - radius;
    } else {
        return 1;
    }
    dx = px - cx;
    dy = py - cy;
    return dx * dx + dy * dy <= radius * radius;
}

static void unpack_rgb(int rgb, int *r, int *g, int *b) {
    *r = (rgb >> 16) & 0xff;
    *g = (rgb >> 8) & 0xff;
    *b = rgb & 0xff;
}

static int utf8_has_wide(const char *text) {
    const unsigned char *p = (const unsigned char *) text;
    while (p && *p) {
        if (*p >= 0x80) return 1;
        p++;
    }
    return 0;
}

static int utf8_to_utf16(const char *text, wchar_t *out, int capacity) {
    int length;
    if (!text || !out || capacity <= 0) return 0;
    if (capacity > 0) out[0] = 0;
    length = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text, -1,
                                 out, capacity);
    if (length == 0)
        length = MultiByteToWideChar(CP_UTF8, 0, text, -1, out, capacity);
    if (length == 0) return 0;
    return length - 1;
}

static HFONT font_for(int size, int bold, int wide) {
    int i;
    if (size < 1) size = 14;
    if (size > 256) size = 256;
    bold = bold ? 1 : 0;
    wide = wide ? 1 : 0;
    for (i = 0; i < g_font_count; i++) {
        if (g_fonts[i].size == size && g_fonts[i].bold == bold &&
            g_fonts[i].wide == wide) {
            return g_fonts[i].font;
        }
    }
    if (g_font_count >= NU_FONT_CACHE) return NULL;
    LOGFONTW lf;
    memset(&lf, 0, sizeof(lf));
    lf.lfHeight = -size;
    lf.lfWeight = bold ? FW_BOLD : FW_NORMAL;
    lf.lfCharSet = DEFAULT_CHARSET;
    lf.lfOutPrecision = OUT_DEFAULT_PRECIS;
    lf.lfClipPrecision = CLIP_DEFAULT_PRECIS;
    lf.lfQuality = CLEARTYPE_QUALITY;
    lf.lfPitchAndFamily = DEFAULT_PITCH | FF_DONTCARE;
    wcscpy(lf.lfFaceName, wide ? L"Microsoft YaHei UI" : L"Segoe UI");
    HFONT font = CreateFontIndirectW(&lf);
    if (!font) {
        wcscpy(lf.lfFaceName, L"Segoe UI");
        font = CreateFontIndirectW(&lf);
    }
    if (!font) return NULL;
    g_fonts[g_font_count].size = size;
    g_fonts[g_font_count].bold = bold;
    g_fonts[g_font_count].wide = wide;
    g_fonts[g_font_count].font = font;
    g_font_count++;
    return font;
}

static HDC metrics_dc(void) {
    if (g_metrics_dc) return g_metrics_dc;
    g_metrics_dc = CreateCompatibleDC(NULL);
    if (!g_metrics_dc) return NULL;
    g_metrics_bitmap = CreateBitmap(1, 1, 1, 32, NULL);
    if (g_metrics_bitmap)
        g_metrics_previous = SelectObject(g_metrics_dc, g_metrics_bitmap);
    return g_metrics_dc;
}

static void event_clear(nu_event_t *event) {
    memset(event, 0, sizeof(*event));
}

static void event_push(const nu_event_t *event) {
    if (g_queue_count >= NU_EVENT_QUEUE) {
        // Drop the oldest event rather than blocking the window procedure.
        g_queue_head = (g_queue_head + 1) % NU_EVENT_QUEUE;
        g_queue_count--;
    }
    g_queue[g_queue_tail] = *event;
    g_queue_tail = (g_queue_tail + 1) % NU_EVENT_QUEUE;
    g_queue_count++;
}

static void event_push_key(int key) {
    nu_event_t event;
    event_clear(&event);
    event.code = 3;
    event.key = key;
    event.shift = (GetKeyState(VK_SHIFT) & 0x8000) ? 1 : 0;
    event.ctrl = (GetKeyState(VK_CONTROL) & 0x8000) ? 1 : 0;
    event.alt = (GetKeyState(VK_MENU) & 0x8000) ? 1 : 0;
    event_push(&event);
}

static void event_push_text_w(const wchar_t *text) {
    nu_event_t event;
    int bytes;
    event_clear(&event);
    if (!text || !*text) return;
    bytes = WideCharToMultiByte(CP_UTF8, 0, text, -1, event.text,
                                NU_EVENT_MAX_TEXT, NULL, NULL);
    if (bytes <= 1) return;
    event.code = 4;
    event_push(&event);
}

static void event_push_click(int x, int y) {
    nu_event_t event;
    event_clear(&event);
    event.code = 1;
    event.x = x;
    event.y = y;
    event.shift = (GetKeyState(VK_SHIFT) & 0x8000) ? 1 : 0;
    event.ctrl = (GetKeyState(VK_CONTROL) & 0x8000) ? 1 : 0;
    event.alt = (GetKeyState(VK_MENU) & 0x8000) ? 1 : 0;
    event_push(&event);
}

static void event_push_scroll(int x, int y, int amount) {
    nu_event_t event;
    event_clear(&event);
    event.code = 5;
    event.x = x;
    event.y = y;
    event.scroll = amount;
    event_push(&event);
}

static void event_push_resize(int width, int height) {
    nu_event_t event;
    event_clear(&event);
    event.code = 7;
    event.width = width;
    event.height = height;
    event_push(&event);
}

static void event_push_close(void) {
    nu_event_t event;
    event_clear(&event);
    event.code = 2;
    event_push(&event);
}

static void event_push_paste(const char *text) {
    nu_event_t event;
    event_clear(&event);
    if (!text || !*text) return;
    snprintf(event.text, sizeof(event.text), "%s", text);
    event.code = 6;
    event_push(&event);
}

static void paint_dib_to_dc(HDC dc, int width, int height) {
    if (!dc || !g_back.dc || !g_back.bits) return;
    if (g_back.width < 1 || g_back.height < 1) return;
    int copy_w = g_back.width < width ? g_back.width : width;
    int copy_h = g_back.height < height ? g_back.height : height;
    if (copy_w < 1 || copy_h < 1) return;
    BitBlt(dc, 0, 0, copy_w, copy_h, g_back.dc, 0, 0, SRCCOPY);
}

static LRESULT CALLBACK naxui_wnd_proc(HWND hwnd, UINT message,
                                       WPARAM wparam, LPARAM lparam) {
    switch (message) {
        case WM_SIZE: {
            int width = (int) LOWORD(lparam);
            int height = (int) HIWORD(lparam);
            if (width < 1 || height < 1) {
                g_win_w = width;
                g_win_h = height;
                return 0;
            }
            g_win_w = width;
            g_win_h = height;
            dib_resize(&g_back, width, height);
            clip_reset();
            event_push_resize(width, height);
            InvalidateRect(hwnd, NULL, FALSE);
            return 0;
        }
        case WM_PAINT: {
            PAINTSTRUCT paint;
            HDC dc = BeginPaint(hwnd, &paint);
            RECT client;
            if (GetClientRect(hwnd, &client))
                paint_dib_to_dc(dc, rect_width(&client), rect_height(&client));
            EndPaint(hwnd, &paint);
            return 0;
        }
        case WM_ERASEBKGND:
            return 1;
        case WM_LBUTTONDOWN:
            SetFocus(hwnd);
            event_push_click(GET_X_LPARAM(lparam), GET_Y_LPARAM(lparam));
            return 0;
        case WM_MOUSEWHEEL: {
            POINT point;
            point.x = GET_X_LPARAM(lparam);
            point.y = GET_Y_LPARAM(lparam);
            ScreenToClient(hwnd, &point);
            int delta = (int) (short) HIWORD(wparam);
            int steps = delta / WHEEL_DELTA;
            if (steps == 0 && delta != 0) steps = delta > 0 ? 1 : -1;
            event_push_scroll(point.x, point.y, steps);
            return 0;
        }
        case WM_KEYDOWN: {
            int ctrl = (GetKeyState(VK_CONTROL) & 0x8000) ? 1 : 0;
            if (ctrl) {
                if (wparam == 'A') {
                    event_push_key(1010);
                    return 0;
                }
                if (wparam == 'C') {
                    event_push_key(1020);
                    return 0;
                }
                if (wparam == 'X') {
                    event_push_key(1021);
                    return 0;
                }
                if (wparam == 'V') {
                    event_push_key(1022);
                    return 0;
                }
            }
            switch (wparam) {
                case VK_BACK: event_push_key(8); return 0;
                case VK_TAB: event_push_key(9); return 0;
                case VK_RETURN: event_push_key(13); return 0;
                case VK_ESCAPE: event_push_key(27); return 0;
                case VK_LEFT: event_push_key(1001); return 0;
                case VK_RIGHT: event_push_key(1002); return 0;
                case VK_HOME: event_push_key(1003); return 0;
                case VK_END: event_push_key(1004); return 0;
                case VK_UP: event_push_key(1005); return 0;
                case VK_DOWN: event_push_key(1006); return 0;
                case VK_DELETE: event_push_key(1007); return 0;
                default: return 0;
            }
        }
        case WM_CHAR: {
            wchar_t ch = (wchar_t) wparam;
            if (ch >= 0xd800 && ch <= 0xdbff) {
                g_pending_high_surrogate = ch;
                g_has_pending_high_surrogate = 1;
                return 0;
            }
            if (ch >= 0xdc00 && ch <= 0xdfff &&
                g_has_pending_high_surrogate) {
                wchar_t pair[3];
                pair[0] = g_pending_high_surrogate;
                pair[1] = ch;
                pair[2] = 0;
                g_has_pending_high_surrogate = 0;
                event_push_text_w(pair);
                return 0;
            }
            g_has_pending_high_surrogate = 0;
            if (ch >= 0x20 && ch != 0x7f && ch != 0) {
                wchar_t single[2];
                single[0] = ch;
                single[1] = 0;
                event_push_text_w(single);
            }
            return 0;
        }
        case WM_CLOSE:
            event_push_close();
            return 0;
        case WM_DESTROY:
            g_hwnd = NULL;
            PostQuitMessage(0);
            return 0;
        default:
            return DefWindowProcW(hwnd, message, wparam, lparam);
    }
}

int nu_open(int width, int height, const char *title) {
    WNDCLASSEXW window_class;
    RECT window_rect;
    wchar_t wide_title[512];
    HINSTANCE instance;
    int title_length;

    if (g_hwnd) nu_close();
    if (width < 1) width = 480;
    if (height < 1) height = 620;

    SetProcessDPIAware();
    instance = GetModuleHandleW(NULL);

    memset(&window_class, 0, sizeof(window_class));
    window_class.cbSize = sizeof(window_class);
    window_class.style = CS_HREDRAW | CS_VREDRAW;
    window_class.lpfnWndProc = naxui_wnd_proc;
    window_class.hInstance = instance;
    window_class.hCursor = LoadCursorW(NULL, (LPCWSTR) IDC_ARROW);
    window_class.hbrBackground = (HBRUSH) GetStockObject(BLACK_BRUSH);
    window_class.lpszClassName = L"NaxUIWin32";
    if (!RegisterClassExW(&window_class) &&
        GetLastError() != ERROR_CLASS_ALREADY_EXISTS) {
        fprintf(stderr, "native: RegisterClassExW failed (%lu)\n",
                (unsigned long) GetLastError());
        return 0;
    }

    title_length = utf8_to_utf16(title ? title : "NaxUI", wide_title, 512);
    (void) title_length;

    window_rect.left = 0;
    window_rect.top = 0;
    window_rect.right = width;
    window_rect.bottom = height;
    AdjustWindowRectEx(&window_rect, WS_OVERLAPPEDWINDOW, FALSE, 0);

    g_hwnd = CreateWindowExW(
            0, L"NaxUIWin32", wide_title,
            WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN | WS_VISIBLE,
            CW_USEDEFAULT, CW_USEDEFAULT,
            window_rect.right - window_rect.left,
            window_rect.bottom - window_rect.top,
            NULL, NULL, instance, NULL);
    if (!g_hwnd) {
        fprintf(stderr, "native: CreateWindowExW failed (%lu)\n",
                (unsigned long) GetLastError());
        return 0;
    }

    g_win_w = width;
    g_win_h = height;
    g_snapshot = 0;
    clip_reset();
    dib_resize(&g_back, width, height);

    ShowWindow(g_hwnd, SW_SHOW);
    UpdateWindow(g_hwnd);
    SetForegroundWindow(g_hwnd);
    SetFocus(g_hwnd);
    return 1;
}

int nu_snapshot_begin(int width, int height) {
    if (width < 1 || height < 1) return 0;
    g_snapshot = 1;
    clip_reset();
    if (!dib_resize(&g_snap, width, height)) {
        g_snapshot = 0;
        return 0;
    }
    memset(g_snap.bits, 0, (size_t) width * (size_t) height * 4U);
    return 1;
}

static uint32_t crc_table[256];
static int crc_ready;

static void crc_init(void) {
    uint32_t value;
    int i;
    if (crc_ready) return;
    for (i = 0; i < 256; i++) {
        value = (uint32_t) i;
        for (int bit = 0; bit < 8; bit++)
            value = (value & 1U) ? (0xedb88320U ^ (value >> 1U)) : (value >> 1U);
        crc_table[i] = value;
    }
    crc_ready = 1;
}

static uint32_t crc32_bytes(const void *data, size_t length) {
    const uint8_t *bytes = (const uint8_t *) data;
    uint32_t crc = 0xffffffffU;
    size_t i;
    crc_init();
    for (i = 0; i < length; i++)
        crc = crc_table[(crc ^ bytes[i]) & 0xffU] ^ (crc >> 8U);
    return crc ^ 0xffffffffU;
}

static uint32_t adler32_bytes(const void *data, size_t length) {
    const uint8_t *bytes = (const uint8_t *) data;
    uint32_t a = 1;
    uint32_t b = 0;
    size_t i;
    for (i = 0; i < length; i++) {
        a = (a + bytes[i]) % 65521U;
        b = (b + a) % 65521U;
    }
    return (b << 16U) | a;
}

static void write_be32(FILE *file, uint32_t value) {
    fputc((int) ((value >> 24U) & 0xffU), file);
    fputc((int) ((value >> 16U) & 0xffU), file);
    fputc((int) ((value >> 8U) & 0xffU), file);
    fputc((int) (value & 0xffU), file);
}

static int png_chunk(FILE *file, const char *type, const uint8_t *data,
                     size_t length) {
    uint32_t crc;
    size_t t;
    size_t i;
    crc_init();
    crc = 0xffffffffU;
    for (t = 0; t < 4; t++)
        crc = crc_table[(crc ^ (uint8_t) type[t]) & 0xffU] ^ (crc >> 8U);
    for (i = 0; i < length; i++)
        crc = crc_table[(crc ^ data[i]) & 0xffU] ^ (crc >> 8U);
    crc ^= 0xffffffffU;
    write_be32(file, (uint32_t) length);
    fwrite(type, 1, 4, file);
    if (length) fwrite(data, 1, length, file);
    write_be32(file, crc);
    return ferror(file) ? 0 : 1;
}

static int write_png(const char *path, nu_dib_t *dib) {
    FILE *file;
    uint8_t *raw;
    uint8_t *zlib;
    size_t raw_length;
    size_t zlib_length;
    size_t offset;
    int x;
    int y;
    uint8_t header[13];
    uint32_t adler;
    static const uint8_t signature[8] = {0x89, 'P', 'N', 'G', 0x0d, 0x0a, 0x1a, 0x0a};

    if (!path || !dib || !dib->bits || dib->width < 1 || dib->height < 1)
        return 0;
    raw_length = (size_t) dib->width * 4U * (size_t) dib->height +
                 (size_t) dib->height;
    raw = (uint8_t *) malloc(raw_length);
    if (!raw) return 0;

    for (y = 0; y < dib->height; y++) {
        uint8_t *dst = raw + (size_t) y * ((size_t) dib->width * 4U + 1U);
        uint8_t *src = (uint8_t *) dib->bits +
                       (size_t) y * (size_t) dib->width * 4U;
        *dst++ = 0; // filter: none
        for (x = 0; x < dib->width; x++) {
            dst[0] = src[2];
            dst[1] = src[1];
            dst[2] = src[0];
            dst[3] = 255;
            dst += 4;
            src += 4;
        }
    }

    zlib_length = raw_length + (raw_length / 65535U + 1U) * 5U + 8U;
    zlib = (uint8_t *) malloc(zlib_length);
    if (!zlib) {
        free(raw);
        return 0;
    }
    offset = 0;
    zlib[offset++] = 0x78;
    zlib[offset++] = 0x01;
    for (size_t at = 0; at < raw_length; at += 65535U) {
        size_t count = raw_length - at;
        int final;
        if (count > 65535U) count = 65535U;
        final = (at + count >= raw_length) ? 1 : 0;
        zlib[offset++] = (uint8_t) final;
        zlib[offset++] = (uint8_t) (count & 0xffU);
        zlib[offset++] = (uint8_t) ((count >> 8U) & 0xffU);
        zlib[offset++] = (uint8_t) ((~count) & 0xffU);
        zlib[offset++] = (uint8_t) (((~count) >> 8U) & 0xffU);
        memcpy(zlib + offset, raw + at, count);
        offset += count;
    }
    adler = adler32_bytes(raw, raw_length);
    zlib[offset++] = (uint8_t) ((adler >> 24U) & 0xffU);
    zlib[offset++] = (uint8_t) ((adler >> 16U) & 0xffU);
    zlib[offset++] = (uint8_t) ((adler >> 8U) & 0xffU);
    zlib[offset++] = (uint8_t) (adler & 0xffU);

    header[0] = (uint8_t) ((dib->width >> 24) & 0xff);
    header[1] = (uint8_t) ((dib->width >> 16) & 0xff);
    header[2] = (uint8_t) ((dib->width >> 8) & 0xff);
    header[3] = (uint8_t) (dib->width & 0xff);
    header[4] = (uint8_t) ((dib->height >> 24) & 0xff);
    header[5] = (uint8_t) ((dib->height >> 16) & 0xff);
    header[6] = (uint8_t) ((dib->height >> 8) & 0xff);
    header[7] = (uint8_t) (dib->height & 0xff);
    header[8] = 8;
    header[9] = 6;
    header[10] = 0;
    header[11] = 0;
    header[12] = 0;

    file = fopen(path, "wb");
    if (!file) {
        free(zlib);
        free(raw);
        return 0;
    }
    fwrite(signature, 1, sizeof(signature), file);
    png_chunk(file, "IHDR", header, sizeof(header));
    png_chunk(file, "IDAT", zlib, offset);
    png_chunk(file, "IEND", NULL, 0);
    int ok = ferror(file) == 0;
    fclose(file);
    free(zlib);
    free(raw);
    return ok;
}

int nu_snapshot_end(const char *path) {
    int status;
    if (!g_snapshot || !g_snap.bits) return 1;
    status = write_png(path, &g_snap) ? 0 : 1;
    dib_free(&g_snap);
    g_snapshot = 0;
    clip_reset();
    return status;
}

void nu_clear(int width, int height, int rgb) {
    nu_dib_t *dib = active_dib();
    int r;
    int g;
    int b;
    if (!dib || !dib->bits) return;
    if (g_snapshot) {
        if (!dib_resize(&g_snap, width, height)) return;
        dib = &g_snap;
    } else {
        if (width > 0 && height > 0 &&
            (width != dib->width || height != dib->height)) {
            if (!dib_resize(&g_back, width, height)) return;
            dib = &g_back;
        }
    }
    unpack_rgb(rgb, &r, &g, &b);
    for (int y = 0; y < dib->height; y++) {
        uint8_t *row = (uint8_t *) dib->bits +
                       (size_t) y * (size_t) dib->width * 4U;
        for (int x = 0; x < dib->width; x++) {
            row[x * 4 + 0] = (uint8_t) b;
            row[x * 4 + 1] = (uint8_t) g;
            row[x * 4 + 2] = (uint8_t) r;
            row[x * 4 + 3] = 255;
        }
    }
}

void nu_rect(int x, int y, int width, int height, int rgb, int alpha,
             int radius) {
    int r;
    int g;
    int b;
    nu_dib_t *dib = active_dib();
    if (!dib || !dib->bits || width <= 0 || height <= 0) return;
    unpack_rgb(rgb, &r, &g, &b);
    if (alpha <= 0) return;
    if (radius <= 0) {
        for (int row = y; row < y + height; row++) {
            for (int col = x; col < x + width; col++)
                blend_pixel(col, row, r, g, b, alpha);
        }
        return;
    }
    for (int row = y; row < y + height; row++) {
        for (int col = x; col < x + width; col++) {
            if (inside_round_rect(col + 0.5, row + 0.5, x, y, width, height,
                                  radius)) {
                blend_pixel(col, row, r, g, b, alpha);
            }
        }
    }
}

void nu_stroke(int x, int y, int width, int height, int rgb, int alpha,
               int radius, int line_width) {
    int r;
    int g;
    int b;
    int inner_x;
    int inner_y;
    int inner_w;
    int inner_h;
    int inner_radius;
    nu_dib_t *dib = active_dib();
    if (!dib || !dib->bits || width <= 0 || height <= 0) return;
    if (line_width < 1) line_width = 1;
    unpack_rgb(rgb, &r, &g, &b);
    if (alpha <= 0) return;
    inner_x = x + line_width;
    inner_y = y + line_width;
    inner_w = width - line_width * 2;
    inner_h = height - line_width * 2;
    inner_radius = radius - line_width;
    if (inner_radius < 0) inner_radius = 0;
    for (int row = y; row < y + height; row++) {
        for (int col = x; col < x + width; col++) {
            double px = col + 0.5;
            double py = row + 0.5;
            if (!inside_round_rect(px, py, x, y, width, height, radius))
                continue;
            if (inner_w > 0 && inner_h > 0 &&
                inside_round_rect(px, py, inner_x, inner_y, inner_w, inner_h,
                                  inner_radius)) {
                continue;
            }
            blend_pixel(col, row, r, g, b, alpha);
        }
    }
}

static double distance_to_segment(double px, double py, double x1, double y1,
                                  double x2, double y2) {
    double dx = x2 - x1;
    double dy = y2 - y1;
    double length_squared = dx * dx + dy * dy;
    double t;
    double cx;
    double cy;
    if (length_squared <= 0.0) {
        dx = px - x1;
        dy = py - y1;
        return sqrt(dx * dx + dy * dy);
    }
    t = ((px - x1) * dx + (py - y1) * dy) / length_squared;
    if (t < 0.0) t = 0.0;
    if (t > 1.0) t = 1.0;
    cx = x1 + dx * t;
    cy = y1 + dy * t;
    dx = px - cx;
    dy = py - cy;
    return sqrt(dx * dx + dy * dy);
}

void nu_line(int x1, int y1, int x2, int y2, int rgb, int alpha,
             int line_width) {
    int r;
    int g;
    int b;
    double radius;
    int min_x;
    int min_y;
    int max_x;
    int max_y;
    nu_dib_t *dib = active_dib();
    if (!dib || !dib->bits) return;
    if (line_width < 1) line_width = 1;
    unpack_rgb(rgb, &r, &g, &b);
    if (alpha <= 0) return;
    radius = line_width * 0.5;
    min_x = (int) floor((x1 < x2 ? x1 : x2) - radius);
    min_y = (int) floor((y1 < y2 ? y1 : y2) - radius);
    max_x = (int) ceil((x1 > x2 ? x1 : x2) + radius);
    max_y = (int) ceil((y1 > y2 ? y1 : y2) + radius);
    for (int row = min_y; row <= max_y; row++) {
        for (int col = min_x; col <= max_x; col++) {
            if (distance_to_segment(col + 0.5, row + 0.5, x1, y1, x2, y2) <=
                radius) {
                blend_pixel(col, row, r, g, b, alpha);
            }
        }
    }
}

void nu_text(int x, int y, const char *text, int size, int bold, int rgb,
             int alpha) {
    wchar_t wide[8192];
    int length;
    HDC dc;
    HFONT font;
    RECT clip;
    int saved;
    nu_dib_t *dib = active_dib();
    (void) alpha; // GDI text is drawn opaque; UI text colors are opaque.
    if (!dib || !dib->dc || !text || !*text) return;
    length = utf8_to_utf16(text, wide, 8192);
    if (length <= 0) return;
    font = font_for(size, bold, utf8_has_wide(text));
    if (!font) return;
    dc = dib->dc;
    clip = current_clip();
    saved = SaveDC(dc);
    IntersectClipRect(dc, clip.left, clip.top, clip.right, clip.bottom);
    SelectObject(dc, font);
    SetBkMode(dc, TRANSPARENT);
    int r = (rgb >> 16) & 0xff;
    int g = (rgb >> 8) & 0xff;
    int b = rgb & 0xff;
    SetTextColor(dc, RGB(r, g, b));
    TextOutW(dc, x, y, wide, length);
    RestoreDC(dc, saved);
}

int nu_measure_text(const char *text, int size, int bold) {
    wchar_t wide[8192];
    int length;
    HDC dc;
    HFONT font;
    SIZE extent;
    int saved;
    if (!text || !*text || size <= 0) return 0;
    length = utf8_to_utf16(text, wide, 8192);
    if (length <= 0) return 0;
    dc = metrics_dc();
    if (!dc) return 0;
    font = font_for(size, bold, utf8_has_wide(text));
    if (!font) return 0;
    saved = SaveDC(dc);
    SelectObject(dc, font);
    if (!GetTextExtentPoint32W(dc, wide, length, &extent)) extent.cx = 0;
    RestoreDC(dc, saved);
    return extent.cx;
}

void nu_push_clip(int x, int y, int width, int height) {
    RECT next;
    if (g_clip_depth >= NU_CLIP_MAX) return;
    next = current_clip();
    RECT add;
    add.left = x;
    add.top = y;
    add.right = x + width;
    add.bottom = y + height;
    next = intersect_rect(next, add);
    g_clip[g_clip_depth] = next;
    g_clip_depth++;
}

void nu_pop_clip(void) {
    if (g_clip_depth > 0) g_clip_depth--;
}

void nu_present(void) {
    RECT client;
    HDC dc;
    if (g_snapshot || !g_hwnd) return;
    if (!GetClientRect(g_hwnd, &client)) return;
    dc = GetDC(g_hwnd);
    if (!dc) return;
    paint_dib_to_dc(dc, rect_width(&client), rect_height(&client));
    ReleaseDC(g_hwnd, dc);
}

int nu_poll(void) {
    MSG message;
    if (g_queue_count == 0) {
        while (g_queue_count == 0 &&
               PeekMessageW(&message, NULL, 0, 0, PM_REMOVE)) {
            if (message.message == WM_QUIT) {
                event_push_close();
                break;
            }
            TranslateMessage(&message);
            DispatchMessageW(&message);
        }
    }
    if (g_queue_count == 0) return 0;
    g_current = g_queue[g_queue_head];
    g_queue_head = (g_queue_head + 1) % NU_EVENT_QUEUE;
    g_queue_count--;
    return g_current.code;
}

int nu_event_x(void) { return g_current.x; }
int nu_event_y(void) { return g_current.y; }
int nu_event_width(void) { return g_current.width; }
int nu_event_height(void) { return g_current.height; }
int nu_event_key(void) { return g_current.key; }
int nu_event_scroll(void) { return g_current.scroll; }
int nu_event_shift(void) { return g_current.shift; }
int nu_event_ctrl(void) { return g_current.ctrl; }
int nu_event_alt(void) { return g_current.alt; }
const char *nu_event_text(void) { return g_current.text; }

void nu_resize(int width, int height) {
    if (width < 1 || height < 1) return;
    g_win_w = width;
    g_win_h = height;
    if (!g_snapshot) {
        dib_resize(&g_back, width, height);
        clip_reset();
    }
}

void nu_set_a11y_json(const char *json) {
    if (!json) return;
    snprintf(g_a11y_json, sizeof(g_a11y_json), "%s", json);
}

static void set_clipboard_text(const char *text) {
    wchar_t wide[8192];
    int length;
    if (!text) return;
    length = utf8_to_utf16(text, wide, 8192);
    if (length <= 0) return;
    if (!OpenClipboard(g_hwnd)) return;
    EmptyClipboard();
    size_t bytes = ((size_t) length + 1U) * sizeof(wchar_t);
    HGLOBAL memory = GlobalAlloc(GMEM_MOVEABLE, bytes);
    if (memory) {
        void *target = GlobalLock(memory);
        if (target) {
            memcpy(target, wide, bytes);
            GlobalUnlock(memory);
            SetClipboardData(CF_UNICODETEXT, memory);
        } else {
            GlobalFree(memory);
        }
    }
    CloseClipboard();
}

void nu_set_clipboard(const char *text) {
    set_clipboard_text(text);
}

void nu_request_paste(void) {
    HANDLE handle;
    wchar_t *wide;
    char utf8[NU_EVENT_MAX_TEXT];
    int bytes;
    if (!OpenClipboard(g_hwnd)) return;
    handle = GetClipboardData(CF_UNICODETEXT);
    if (handle) {
        wide = (wchar_t *) GlobalLock(handle);
        if (wide) {
            bytes = WideCharToMultiByte(CP_UTF8, 0, wide, -1, utf8,
                                        sizeof(utf8), NULL, NULL);
            GlobalUnlock(handle);
            if (bytes > 1) event_push_paste(utf8);
        }
    }
    CloseClipboard();
}

int nu_preedit_active(void) { return g_preedit_active; }
const char *nu_preedit_text(void) { return g_preedit_text; }
int nu_preedit_caret(void) { return g_preedit_caret; }
void nu_preedit_reset(void) {
    g_preedit_active = 0;
    g_preedit_text[0] = 0;
    g_preedit_caret = 0;
}
const char *nu_present_backend_name(void) { return "win32-gdi"; }
const char *nu_present_backend_reason(void) { return "gdi-dib"; }
int nu_metal_available(void) { return 0; }
void nu_set_spot(int x, int y) { (void) x; (void) y; }
void nu_preedit_draw(int x, int y, int size, int caret_x, int text_w) {
    (void) x;
    (void) y;
    (void) size;
    (void) caret_x;
    (void) text_w;
}

void nu_close(void) {
    if (g_hwnd) {
        HWND closing = g_hwnd;
        g_hwnd = NULL;
        DestroyWindow(closing);
    }
    dib_free(&g_back);
    dib_free(&g_snap);
    g_snapshot = 0;
    clip_reset();
    g_queue_head = 0;
    g_queue_tail = 0;
    g_queue_count = 0;
    event_clear(&g_current);
    g_preedit_active = 0;
    g_preedit_text[0] = 0;
    g_preedit_caret = 0;
    g_has_pending_high_surrogate = 0;
    for (int i = 0; i < g_font_count; i++) {
        if (g_fonts[i].font) DeleteObject(g_fonts[i].font);
        g_fonts[i].font = NULL;
    }
    g_font_count = 0;
    if (g_metrics_dc) {
        if (g_metrics_previous) SelectObject(g_metrics_dc, g_metrics_previous);
        DeleteDC(g_metrics_dc);
        g_metrics_dc = NULL;
    }
    if (g_metrics_bitmap) {
        DeleteObject(g_metrics_bitmap);
        g_metrics_bitmap = NULL;
    }
    g_metrics_previous = NULL;
}
