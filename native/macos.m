// Native macOS backend for NaxUI.
//
// This is a real Cocoa backend, not a descriptor.  It owns an NSWindow and an
// NSView event lifecycle, paints into a CoreGraphics bitmap, and presents that
// bitmap through the same nu_* primitive boundary used by the other native
// backends.  When Metal is available the bitmap is uploaded to a texture and
// presented by a CAMetalLayer; CoreGraphics/NSImage remains the fallback.
// The shared Nax node tree still comes from core/paint.n; this file only
// implements primitives, events, and platform services.
//
// CoreGraphics plus CoreText remains the raster/text layer for every path.
// Retina displays render at the view's backing scale while layout and text
// metrics stay in points.  The Metal path is a real GPU present path, not a
// claim based on compile-time availability: it is marked active only after a
// drawable frame has been submitted successfully.

#import <AppKit/AppKit.h>
#import <CoreText/CoreText.h>
#import <ImageIO/ImageIO.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>

#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define NU_EVENT_MAX_TEXT 1024
#define NU_EVENT_QUEUE 64
#define NU_CLIP_MAX 32
#define NU_FONT_CACHE 64
#define NU_EVENT_REDRAW 8
#define NU_A11Y_JSON_MAX 16384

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
    CGContextRef ctx;
    int logical_width;
    int logical_height;
    int scale;
} nu_surface_t;

static nu_event_t g_queue[NU_EVENT_QUEUE];
static int g_queue_head;
static int g_queue_tail;
static int g_queue_count;
static nu_event_t g_current;

static CGRect g_clip[NU_CLIP_MAX];
static int g_clip_depth;

static nu_surface_t g_back;
static nu_surface_t g_snap;
static int g_snapshot;
static int g_pixel_scale = 1;

static CTFontRef g_fonts[NU_FONT_CACHE];
static int g_font_sizes[NU_FONT_CACHE];
static int g_font_bolds[NU_FONT_CACHE];
static int g_font_count;

static char g_a11y_json[NU_A11Y_JSON_MAX];
static int g_preedit_active;
static char g_preedit_text[512];
static int g_preedit_caret;
static int g_preedit_caret_utf16;
static int g_preedit_utf16_len;
static int g_spot_x;
static int g_spot_y;
static int g_spot_set;
static int g_key_input_handled;

typedef enum {
    NU_PRESENT_UNKNOWN = 0,
    NU_PRESENT_METAL,
    NU_PRESENT_COREGRAPHICS
} nu_present_kind_t;

static nu_present_kind_t g_present_backend;
static int g_present_frames;
static int g_metal_frames;
static char g_present_reason[256];

static id<MTLDevice> g_mtl_device;
static id<MTLCommandQueue> g_mtl_queue;
static id<MTLLibrary> g_mtl_library;
static id<MTLRenderPipelineState> g_mtl_pipeline;
static id<MTLTexture> g_mtl_texture;
static CAMetalLayer *g_mtl_layer;
static int g_mtl_texture_width;
static int g_mtl_texture_height;
static int g_mtl_ready;
static int g_mtl_failed;
static char g_mtl_reason[256];
static char g_mtl_device_name[128];

static NSArray *g_a11y_children;
static NSString *g_a11y_root_label;
static NSString *g_a11y_root_hint;

@class NaxUIView;
@class NaxUIDelegate;

static NSApplication *g_app;
static NSWindow *g_window;
static NaxUIView *g_view;
static NaxUIDelegate *g_delegate;
static int g_window_open;

#ifdef NAXUI_MACOS_TEST_CONTROL
static FILE *g_control;
static unsigned long g_test_event_number = 1;
#endif

static void nui_event_push(const nu_event_t *event);
static void nui_event_push_click(int x, int y, int shift, int ctrl, int alt);
static void nui_event_push_key(int key, int shift, int ctrl, int alt);
static void nui_event_push_text(const char *text);
static void nui_event_push_resize(int width, int height);
static void nui_event_push_close(void);
static void nui_event_push_scroll(int x, int y, int amount);
static void nui_event_push_paste(const char *text);
static void nui_event_push_redraw(void);
static void nui_handle_key_event(NSEvent *event);
static void nui_refresh_backing_scale(void);
static void nui_set_preedit(NSString *text, NSRange selected_range);
static void nui_clear_preedit(void);
static void nui_metal_shutdown(void);
static int nui_metal_init(void);
static int nui_metal_present(void);
static void nui_a11y_rebuild(void);
#ifdef NAXUI_MACOS_TEST_CONTROL
static void nui_test_log_key_down(NSEvent *event);
static void nui_test_emit_ime_state(const char *event, NSString *committed);
static void nui_test_emit_native_a11y(const char *label);
#endif
static void nui_test_init(void);
static void nui_test_pump(void);
void nu_close(void);
int nu_preedit_active(void);
const char *nu_preedit_text(void);
int nu_preedit_caret(void);

@interface NaxUIView : NSView <NSTextInputClient>
@property(nonatomic, strong) NSImage *nuiImage;
@end

static nu_surface_t *nui_active_surface(void) {
    return g_snapshot ? &g_snap : &g_back;
}

static void nui_surface_free(nu_surface_t *surface) {
    if (!surface) return;
    if (surface->ctx) CGContextRelease(surface->ctx);
    memset(surface, 0, sizeof(*surface));
}

static int nui_surface_alloc(nu_surface_t *surface, int logical_width,
                             int logical_height, int scale) {
    int pixel_width;
    int pixel_height;
    CGColorSpaceRef color_space;
    CGContextRef ctx;

    if (!surface || logical_width < 1 || logical_height < 1) return 0;
    if (scale < 1) scale = 1;
    if (surface->ctx && surface->logical_width == logical_width &&
        surface->logical_height == logical_height && surface->scale == scale) {
        return 1;
    }

    nui_surface_free(surface);
    pixel_width = logical_width * scale;
    pixel_height = logical_height * scale;
    color_space = CGColorSpaceCreateDeviceRGB();
    if (!color_space) return 0;
    ctx = CGBitmapContextCreate(NULL, (size_t) pixel_width,
                                (size_t) pixel_height, 8,
                                (size_t) pixel_width * 4U, color_space,
                                kCGImageAlphaPremultipliedLast |
                                    kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(color_space);
    if (!ctx) return 0;

    CGContextSetShouldAntialias(ctx, true);
    CGContextSetAllowsAntialiasing(ctx, true);
    CGContextSetInterpolationQuality(ctx, kCGInterpolationNone);
    CGContextTranslateCTM(ctx, 0, (CGFloat) pixel_height);
    CGContextScaleCTM(ctx, (CGFloat) scale, (CGFloat) -scale);

    surface->ctx = ctx;
    surface->logical_width = logical_width;
    surface->logical_height = logical_height;
    surface->scale = scale;
    return 1;
}

static CGRect nui_full_clip(const nu_surface_t *surface) {
    return CGRectMake(0, 0, surface ? surface->logical_width : 0,
                      surface ? surface->logical_height : 0);
}

static CGRect nui_current_clip(void) {
    nu_surface_t *surface = nui_active_surface();
    if (g_clip_depth > 0) return g_clip[g_clip_depth - 1];
    return nui_full_clip(surface);
}

static void nui_clip_reset(void) {
    g_clip_depth = 0;
}

static void nui_clip_begin(CGContextRef ctx) {
    CGContextSaveGState(ctx);
    CGContextClipToRect(ctx, nui_current_clip());
}

static void nui_unpack_rgb(int rgb, CGFloat *r, CGFloat *g, CGFloat *b) {
    *r = ((rgb >> 16) & 0xff) / 255.0;
    *g = ((rgb >> 8) & 0xff) / 255.0;
    *b = (rgb & 0xff) / 255.0;
}

static void nui_set_fill(CGContextRef ctx, int rgb, int alpha) {
    CGFloat r;
    CGFloat g;
    CGFloat b;
    if (alpha < 0) alpha = 0;
    if (alpha > 255) alpha = 255;
    nui_unpack_rgb(rgb, &r, &g, &b);
    CGContextSetRGBFillColor(ctx, r, g, b, alpha / 255.0);
}

static CTFontRef nui_font_for(int size, int bold) {
    int i;
    CTFontRef font;
    if (size < 1) size = 14;
    if (size > 256) size = 256;
    bold = bold ? 1 : 0;
    for (i = 0; i < g_font_count; i++) {
        if (g_font_sizes[i] == size && g_font_bolds[i] == bold)
            return g_fonts[i];
    }
    if (g_font_count >= NU_FONT_CACHE) return NULL;
    font = CTFontCreateUIFontForLanguage(
        bold ? kCTFontUIFontEmphasizedSystem : kCTFontUIFontSystem,
        (CGFloat) size, NULL);
    if (!font) font = CTFontCreateWithName(CFSTR("Helvetica"), (CGFloat) size,
                                           NULL);
    if (!font) return NULL;
    g_fonts[g_font_count] = font;
    g_font_sizes[g_font_count] = size;
    g_font_bolds[g_font_count] = bold;
    g_font_count++;
    return font;
}

static CTLineRef nui_make_line(const char *text, int size, int bold,
                               CGFloat *ascent) {
    CFStringRef string;
    CTFontRef font;
    CFMutableAttributedStringRef attributed;
    CTLineRef line;
    CFRange range;
    CGFloat line_ascent = 0;
    CGFloat descent = 0;
    CGFloat leading = 0;

    if (ascent) *ascent = 0;
    if (!text || !text[0] || size <= 0) return NULL;
    font = nui_font_for(size, bold);
    if (!font) return NULL;
    string = CFStringCreateWithCString(kCFAllocatorDefault, text,
                                       kCFStringEncodingUTF8);
    if (!string) return NULL;
    attributed = CFAttributedStringCreateMutable(kCFAllocatorDefault, 0);
    if (!attributed) {
        CFRelease(string);
        return NULL;
    }
    CFAttributedStringReplaceString(attributed, CFRangeMake(0, 0), string);
    CFRelease(string);
    range = CFRangeMake(0, CFAttributedStringGetLength(attributed));
    CFAttributedStringSetAttribute(attributed, range, kCTFontAttributeName,
                                   font);
    line = CTLineCreateWithAttributedString(attributed);
    CFRelease(attributed);
    if (!line) return NULL;
    CTLineGetTypographicBounds(line, &line_ascent, &descent, &leading);
    if (ascent) *ascent = line_ascent;
    return line;
}

static void nui_event_clear(nu_event_t *event) {
    memset(event, 0, sizeof(*event));
}

static void nui_event_push(const nu_event_t *event) {
    if (g_queue_count >= NU_EVENT_QUEUE) {
        g_queue_head = (g_queue_head + 1) % NU_EVENT_QUEUE;
        g_queue_count--;
    }
    g_queue[g_queue_tail] = *event;
    g_queue_tail = (g_queue_tail + 1) % NU_EVENT_QUEUE;
    g_queue_count++;
}

static void nui_event_push_click(int x, int y, int shift, int ctrl, int alt) {
    nu_event_t event;
    nui_event_clear(&event);
    event.code = 1;
    event.x = x;
    event.y = y;
    event.shift = shift ? 1 : 0;
    event.ctrl = ctrl ? 1 : 0;
    event.alt = alt ? 1 : 0;
    nui_event_push(&event);
}

static void nui_event_push_key(int key, int shift, int ctrl, int alt) {
    nu_event_t event;
    nui_event_clear(&event);
    event.code = 3;
    event.key = key;
    event.shift = shift ? 1 : 0;
    event.ctrl = ctrl ? 1 : 0;
    event.alt = alt ? 1 : 0;
    nui_event_push(&event);
}

static void nui_event_push_text(const char *text) {
    nu_event_t event;
    if (!text || !text[0]) return;
#ifdef NAXUI_MACOS_TEST_CONTROL
    fprintf(stderr, "SMOKE text-push text=%s\n", text);
    fflush(stderr);
#endif
    nui_event_clear(&event);
    snprintf(event.text, sizeof(event.text), "%s", text);
    event.code = 4;
    nui_event_push(&event);
}

static void nui_event_push_resize(int width, int height) {
    nu_event_t event;
    if (width < 1 || height < 1) return;
    if (g_queue_count > 0) {
        int previous = (g_queue_tail + NU_EVENT_QUEUE - 1) % NU_EVENT_QUEUE;
        if (g_queue[previous].code == 7) {
            g_queue[previous].width = width;
            g_queue[previous].height = height;
            return;
        }
    }
    nui_event_clear(&event);
    event.code = 7;
    event.width = width;
    event.height = height;
    nui_event_push(&event);
}

static void nui_event_push_close(void) {
    nu_event_t event;
    nui_event_clear(&event);
    event.code = 2;
    nui_event_push(&event);
}

static void nui_event_push_scroll(int x, int y, int amount) {
    nu_event_t event;
    nui_event_clear(&event);
    event.code = 5;
    event.x = x;
    event.y = y;
    event.scroll = amount;
    nui_event_push(&event);
}

static void nui_event_push_paste(const char *text) {
    nu_event_t event;
    if (!text || !text[0]) return;
    nui_event_clear(&event);
    snprintf(event.text, sizeof(event.text), "%s", text);
    event.code = 6;
    nui_event_push(&event);
}

static void nui_event_push_redraw(void) {
    nu_event_t event;
    int i;
    for (i = 0; i < g_queue_count; i++) {
        int at = (g_queue_head + i) % NU_EVENT_QUEUE;
        if (g_queue[at].code == NU_EVENT_REDRAW) return;
    }
    nui_event_clear(&event);
    event.code = NU_EVENT_REDRAW;
    nui_event_push(&event);
}

#ifdef NAXUI_MACOS_TEST_CONTROL
static void nui_test_log_key_down(NSEvent *event) {
    NSString *characters = event.characters;
    const char *utf8;
    if (characters.length == 0) return;
    utf8 = characters.UTF8String;
    if (!utf8 || !utf8[0]) return;
    fprintf(stderr, "SMOKE key-down chars=%s length=%lu\n", utf8,
            (unsigned long) characters.length);
    fflush(stderr);
}

static void nui_test_emit_ime_state(const char *event, NSString *committed) {
    printf("SMOKE ime-state event=%s active=%d text=%s utf16-len=%d "
           "caret-utf16=%d caret-bytes=%d",
           event ? event : "state", g_preedit_active, g_preedit_text,
           g_preedit_utf16_len, g_preedit_caret_utf16, g_preedit_caret);
    if (committed) printf(" committed=%s", committed.UTF8String);
    printf("\n");
    fflush(stdout);
}

static unsigned long long nui_framebuffer_hash(void) {
    nu_surface_t *surface = &g_back;
    const uint8_t *bytes;
    size_t length;
    unsigned long long hash = 1469598103934665603ULL;
    size_t i;
    if (!surface->ctx) return 0;
    bytes = (const uint8_t *) CGBitmapContextGetData(surface->ctx);
    if (!bytes) return 0;
    length = CGBitmapContextGetBytesPerRow(surface->ctx) *
             CGBitmapContextGetHeight(surface->ctx);
    for (i = 0; i < length; i++) {
        hash ^= bytes[i];
        hash *= 1099511628211ULL;
    }
    return hash;
}

static int nui_framebuffer_colors(void) {
    nu_surface_t *surface = &g_back;
    const uint8_t *bytes;
    size_t width;
    size_t height;
    size_t stride;
    size_t step_x;
    size_t step_y;
    unsigned char seen[1 << 15] = {0};
    int colors = 0;
    size_t y;
    if (!surface->ctx) return 0;
    bytes = (const uint8_t *) CGBitmapContextGetData(surface->ctx);
    if (!bytes) return 0;
    width = (size_t) CGBitmapContextGetWidth(surface->ctx);
    height = (size_t) CGBitmapContextGetHeight(surface->ctx);
    stride = (size_t) CGBitmapContextGetBytesPerRow(surface->ctx);
    step_x = width > 320 ? width / 320 : 1;
    step_y = height > 240 ? height / 240 : 1;
    for (y = 0; y < height; y += step_y) {
        size_t x;
        for (x = 0; x < width; x += step_x) {
            const uint8_t *pixel = bytes + y * stride + x * 4U;
            unsigned int slot =
                ((unsigned int) (pixel[0] >> 3) << 10) |
                ((unsigned int) (pixel[1] >> 3) << 5) |
                ((unsigned int) (pixel[2] >> 3));
            if (!seen[slot]) {
                seen[slot] = 1;
                colors++;
            }
        }
    }
    return colors;
}
#endif

static void nui_clear_preedit(void) {
    int redraw = g_preedit_active || g_preedit_text[0];
    g_preedit_active = 0;
    g_preedit_text[0] = 0;
    g_preedit_caret = 0;
    g_preedit_caret_utf16 = 0;
    g_preedit_utf16_len = 0;
    if (redraw) nui_event_push_redraw();
}

static void nui_set_preedit(NSString *text, NSRange selected_range) {
    NSString *clipped;
    NSString *prefix;
    NSUInteger caret_utf16;
    NSUInteger bytes;
    const char *utf8;

    if (!text || text.length == 0) {
        nui_clear_preedit();
#ifdef NAXUI_MACOS_TEST_CONTROL
        nui_test_emit_ime_state("mark", nil);
#endif
        return;
    }

    clipped = text;
    while (clipped.length > 0 &&
           [clipped lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 511) {
        clipped = [clipped substringToIndex:clipped.length - 1];
    }
    utf8 = clipped.UTF8String;
    if (!utf8) {
        nui_clear_preedit();
#ifdef NAXUI_MACOS_TEST_CONTROL
        nui_test_emit_ime_state("mark", nil);
#endif
        return;
    }
    caret_utf16 = selected_range.location == NSNotFound
                      ? clipped.length
                      : MIN(selected_range.location, clipped.length);
    prefix = [clipped substringToIndex:caret_utf16];
    bytes = [prefix lengthOfBytesUsingEncoding:NSUTF8StringEncoding];

    snprintf(g_preedit_text, sizeof(g_preedit_text), "%s", utf8);
    g_preedit_active = 1;
    g_preedit_utf16_len = (int) clipped.length;
    g_preedit_caret_utf16 = (int) caret_utf16;
    g_preedit_caret = (int) bytes;
    nui_event_push_redraw();
#ifdef NAXUI_MACOS_TEST_CONTROL
    nui_test_emit_ime_state("mark", nil);
#endif
}

static int nui_write_image_png(CGImageRef image, const char *path) {
    CFURLRef url;
    CGImageDestinationRef destination;
    int ok;
    if (!image || !path || !path[0]) return 0;
    url = CFURLCreateFromFileSystemRepresentation(
        kCFAllocatorDefault, (const UInt8 *) path, (CFIndex) strlen(path),
        false);
    if (!url) return 0;
    destination = CGImageDestinationCreateWithURL(url, CFSTR("public.png"), 1,
                                                   NULL);
    CFRelease(url);
    if (!destination) return 0;
    CGImageDestinationAddImage(destination, image, NULL);
    ok = CGImageDestinationFinalize(destination) ? 1 : 0;
    CFRelease(destination);
    return ok;
}

static int nui_write_png(CGContextRef ctx, const char *path) {
    CGImageRef image;
    int ok;
    if (!ctx || !path || !path[0]) return 0;
    image = CGBitmapContextCreateImage(ctx);
    if (!image) return 0;
    ok = nui_write_image_png(image, path);
    CGImageRelease(image);
    return ok;
}

static int nui_write_rgba_png(const uint8_t *rgba, int width, int height,
                              const char *path) {
    CGColorSpaceRef color_space;
    CFDataRef data;
    CGDataProviderRef provider;
    CGImageRef image;
    int ok;
    size_t length;
    if (!rgba || width < 1 || height < 1 || !path || !path[0]) return 0;
    length = (size_t) width * (size_t) height * 4U;
    data = CFDataCreate(kCFAllocatorDefault, rgba, (CFIndex) length);
    if (!data) return 0;
    provider = CGDataProviderCreateWithCFData(data);
    CFRelease(data);
    if (!provider) return 0;
    color_space = CGColorSpaceCreateDeviceRGB();
    if (!color_space) {
        CGDataProviderRelease(provider);
        return 0;
    }
    image = CGImageCreate((size_t) width, (size_t) height, 8, 32,
                          (size_t) width * 4U, color_space,
                          kCGImageAlphaPremultipliedLast |
                              kCGBitmapByteOrder32Big,
                          provider, NULL, false, kCGRenderingIntentDefault);
    CGColorSpaceRelease(color_space);
    CGDataProviderRelease(provider);
    if (!image) return 0;
    ok = nui_write_image_png(image, path);
    CGImageRelease(image);
    return ok;
}

static NSString *nui_metal_shader_source(void) {
    return @"#include <metal_stdlib>\n"
            "using namespace metal;\n"
            "struct NaxVOut { float4 position [[position]]; float2 uv; };\n"
            "vertex NaxVOut nax_vertex(uint vid [[vertex_id]]) {\n"
            "  float2 pos[4] = { float2(-1.0, -1.0), float2(1.0, -1.0),"
            " float2(-1.0, 1.0), float2(1.0, 1.0) };\n"
            "  float2 uv[4] = { float2(0.0, 1.0), float2(1.0, 1.0),"
            " float2(0.0, 0.0), float2(1.0, 0.0) };\n"
            "  NaxVOut out; out.position = float4(pos[vid], 0.0, 1.0);\n"
            "  out.uv = uv[vid]; return out;\n"
            "}\n"
            "fragment float4 nax_fragment(NaxVOut in [[stage_in]],"
            " texture2d<float> tex [[texture(0)]]) {\n"
            "  constexpr sampler s(coord::normalized, filter::nearest,"
            " address::clamp_to_edge);\n"
            "  return tex.sample(s, in.uv);\n"
            "}\n"
            "fragment float4 nax_probe_fragment(NaxVOut in [[stage_in]]) {\n"
            "  if (in.uv.x < 0.5 && in.uv.y < 0.5) return float4(1,0,0,1);\n"
            "  if (in.uv.x >= 0.5 && in.uv.y < 0.5) return float4(0,1,0,1);\n"
            "  if (in.uv.x < 0.5 && in.uv.y >= 0.5) return float4(0,0,1,1);\n"
            "  return float4(1,1,1,1);\n"
            "}\n";
}

static void nui_copy_reason(char *destination, size_t capacity,
                            NSString *reason) {
    if (!destination || capacity == 0) return;
    if (!reason) {
        destination[0] = 0;
        return;
    }
    snprintf(destination, capacity, "%s", reason.UTF8String);
}

static id<MTLRenderPipelineState> nui_metal_make_pipeline(
    id<MTLDevice> device, id<MTLLibrary> library, NSString *fragment_name,
    MTLPixelFormat pixel_format) {
    MTLRenderPipelineDescriptor *descriptor;
    id<MTLFunction> vertex_function;
    id<MTLFunction> fragment_function;
    NSError *error = nil;
    id<MTLRenderPipelineState> pipeline;
    if (!device || !library || !fragment_name) return nil;
    vertex_function = [library newFunctionWithName:@"nax_vertex"];
    fragment_function = [library newFunctionWithName:fragment_name];
    if (!vertex_function || !fragment_function) return nil;
    descriptor = [[MTLRenderPipelineDescriptor alloc] init];
    descriptor.label = @"NaxUI present";
    descriptor.vertexFunction = vertex_function;
    descriptor.fragmentFunction = fragment_function;
    descriptor.colorAttachments[0].pixelFormat = pixel_format;
    pipeline = [device newRenderPipelineStateWithDescriptor:descriptor
                                                    error:&error];
    if (!pipeline && error) {
        fprintf(stderr, "[NaxUI] Metal pipeline error: %s\n",
                error.localizedDescription.UTF8String);
    }
    return pipeline;
}

static void nui_metal_fail(const char *reason) {
    const char *value = reason && reason[0] ? reason : "metal-unavailable";
    snprintf(g_mtl_reason, sizeof(g_mtl_reason), "%s", value);
    snprintf(g_present_reason, sizeof(g_present_reason), "%s", value);
    g_mtl_failed = 1;
    g_present_backend = NU_PRESENT_COREGRAPHICS;
    if (g_view && g_mtl_layer && g_view.layer == g_mtl_layer) {
        [g_view setWantsLayer:NO];
        g_view.layer = nil;
    }
    g_mtl_layer = nil;
    printf("RENDER backend=coregraphics fallback=1 reason=%s\n", value);
    fflush(stdout);
}

static int nui_metal_init(void) {
    const char *forced;
    NSError *error = nil;
    MTLTextureDescriptor *descriptor;
    g_present_backend = NU_PRESENT_UNKNOWN;
    g_present_reason[0] = 0;
    forced = getenv("NAXUI_MACOS_RENDER");
    if (forced && strcmp(forced, "coregraphics") == 0) {
        nui_metal_fail("forced-by-env");
        return 0;
    }
    g_mtl_device = MTLCreateSystemDefaultDevice();
    if (!g_mtl_device) {
        nui_metal_fail("no-metal-device");
        return 0;
    }
    snprintf(g_mtl_device_name, sizeof(g_mtl_device_name), "%s",
             g_mtl_device.name.UTF8String);
    g_mtl_queue = [g_mtl_device newCommandQueue];
    if (!g_mtl_queue) {
        nui_metal_fail("no-command-queue");
        return 0;
    }
    g_mtl_library = [g_mtl_device newLibraryWithSource:nui_metal_shader_source()
                                                options:nil
                                                  error:&error];
    if (!g_mtl_library) {
        char reason[256];
        nui_copy_reason(reason, sizeof(reason),
                        error ? error.localizedDescription : @"shader-compile");
        nui_metal_fail(reason);
        return 0;
    }
    g_mtl_pipeline = nui_metal_make_pipeline(
        g_mtl_device, g_mtl_library, @"nax_fragment", MTLPixelFormatBGRA8Unorm);
    if (!g_mtl_pipeline) {
        nui_metal_fail("no-render-pipeline");
        return 0;
    }
    g_mtl_layer = [CAMetalLayer layer];
    g_mtl_layer.device = g_mtl_device;
    g_mtl_layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
    g_mtl_layer.framebufferOnly = YES;
    g_mtl_layer.opaque = YES;
    g_mtl_layer.contentsScale = g_pixel_scale;
    descriptor = [MTLTextureDescriptor
        texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                     width:1
                                    height:1
                                 mipmapped:NO];
    descriptor.usage = MTLTextureUsageShaderRead;
    g_mtl_texture = [g_mtl_device newTextureWithDescriptor:descriptor];
    if (!g_mtl_texture) {
        nui_metal_fail("no-source-texture");
        return 0;
    }
    g_mtl_texture_width = 1;
    g_mtl_texture_height = 1;
    g_mtl_ready = 1;
    g_mtl_failed = 0;
    g_mtl_reason[0] = 0;
    g_present_reason[0] = 0;
    printf("[NaxUI] render candidate=metal device=%s\n", g_mtl_device_name);
    fflush(stdout);
    return 1;
}

static void nui_metal_shutdown(void) {
    if (g_view && g_mtl_layer && g_view.layer == g_mtl_layer) {
        [g_view setWantsLayer:NO];
        g_view.layer = nil;
    }
    g_mtl_layer = nil;
    g_mtl_texture = nil;
    g_mtl_pipeline = nil;
    g_mtl_library = nil;
    g_mtl_queue = nil;
    g_mtl_device = nil;
    g_mtl_ready = 0;
    g_mtl_failed = 0;
    g_mtl_texture_width = 0;
    g_mtl_texture_height = 0;
}

static int nui_metal_present(void) {
    size_t width;
    size_t height;
    size_t stride;
    const void *bytes;
    id<CAMetalDrawable> drawable;
    id<MTLCommandBuffer> command_buffer;
    MTLRenderPassDescriptor *pass;
    id<MTLRenderCommandEncoder> encoder;
    if (!g_mtl_ready || g_mtl_failed || !g_view || !g_window ||
        !g_back.ctx || !g_mtl_layer) {
        return 0;
    }
    width = (size_t) CGBitmapContextGetWidth(g_back.ctx);
    height = (size_t) CGBitmapContextGetHeight(g_back.ctx);
    stride = (size_t) CGBitmapContextGetBytesPerRow(g_back.ctx);
    bytes = CGBitmapContextGetData(g_back.ctx);
    if (!bytes || width < 1 || height < 1) return 0;
    if (!g_mtl_texture || g_mtl_texture_width != (int) width ||
        g_mtl_texture_height != (int) height) {
        MTLTextureDescriptor *descriptor = [MTLTextureDescriptor
            texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                         width:width
                                        height:height
                                     mipmapped:NO];
        descriptor.usage = MTLTextureUsageShaderRead;
        g_mtl_texture = [g_mtl_device newTextureWithDescriptor:descriptor];
        if (!g_mtl_texture) {
            nui_metal_fail("no-frame-texture");
            return 0;
        }
        g_mtl_texture_width = (int) width;
        g_mtl_texture_height = (int) height;
    }
    [g_mtl_texture replaceRegion:MTLRegionMake2D(0, 0, width, height)
                     mipmapLevel:0
                       withBytes:bytes
                     bytesPerRow:stride];
    g_mtl_layer.contentsScale = g_pixel_scale;
    g_mtl_layer.frame = g_view.bounds;
    g_mtl_layer.drawableSize = CGSizeMake((CGFloat) width, (CGFloat) height);
    drawable = [g_mtl_layer nextDrawable];
    if (!drawable) {
        nui_metal_fail("drawable-unavailable");
        return 0;
    }
    command_buffer = [g_mtl_queue commandBuffer];
    if (!command_buffer) {
        nui_metal_fail("no-command-buffer");
        return 0;
    }
    pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = drawable.texture;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1);
    encoder = [command_buffer renderCommandEncoderWithDescriptor:pass];
    if (!encoder) {
        nui_metal_fail("no-render-encoder");
        return 0;
    }
    [encoder setRenderPipelineState:g_mtl_pipeline];
    [encoder setFragmentTexture:g_mtl_texture atIndex:0];
    [encoder drawPrimitives:MTLPrimitiveTypeTriangleStrip
                vertexStart:0
                vertexCount:4];
    [encoder endEncoding];
    [command_buffer presentDrawable:drawable];
    [command_buffer commit];
    [command_buffer waitUntilCompleted];
    if (command_buffer.status == MTLCommandBufferStatusError) {
        nui_metal_fail(command_buffer.error.localizedDescription.UTF8String);
        return 0;
    }
    g_view.nuiImage = nil;
    g_metal_frames++;
    g_present_frames++;
    g_present_backend = NU_PRESENT_METAL;
    g_present_reason[0] = 0;
    if (g_metal_frames == 1) {
        printf("RENDER backend=metal first-frame=1 frames=%d drawable=%dx%d "
               "device=%s\n",
               g_metal_frames, (int) width, (int) height, g_mtl_device_name);
        fflush(stdout);
    }
    return 1;
}

int nu_metal_available(void) {
    @autoreleasepool {
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        return device ? 1 : 0;
    }
}

int nu_metal_selftest(int size, const char *path) {
    @autoreleasepool {
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        id<MTLCommandQueue> queue;
        id<MTLLibrary> library;
        id<MTLRenderPipelineState> pipeline;
        MTLTextureDescriptor *texture_descriptor;
        id<MTLTexture> texture;
        id<MTLCommandBuffer> command_buffer;
        MTLRenderPassDescriptor *pass;
        id<MTLRenderCommandEncoder> encoder;
        id<MTLBlitCommandEncoder> blit;
        id<MTLBuffer> readback;
        NSError *error = nil;
        size_t bytes_per_row;
        size_t total_bytes;
        const uint8_t *bgra;
        uint8_t *rgba;
        unsigned long long hash = 1469598103934665603ULL;
        unsigned int quadrants = 0;
        int colors = 0;
        unsigned char seen[1 << 15] = {0};
        int red_quadrants = 0;
        int green_quadrants = 0;
        int blue_quadrants = 0;
        int white_quadrants = 0;
        int x;
        int y;
        size_t i;
        if (size < 8) size = 64;
        if (size > 1024) size = 1024;
        if (!device) {
            printf("METAL offscreen unavailable reason=no-metal-device\n");
            fflush(stdout);
            return 0;
        }
        queue = [device newCommandQueue];
        library = [device newLibraryWithSource:nui_metal_shader_source()
                                       options:nil
                                         error:&error];
        if (!queue || !library) {
            printf("METAL offscreen unavailable reason=%s\n",
                   error ? error.localizedDescription.UTF8String
                         : "device-or-library");
            fflush(stdout);
            return 0;
        }
        pipeline = nui_metal_make_pipeline(device, library,
                                           @"nax_probe_fragment",
                                           MTLPixelFormatBGRA8Unorm);
        if (!pipeline) {
            printf("METAL offscreen unavailable reason=no-render-pipeline\n");
            fflush(stdout);
            return 0;
        }
        texture_descriptor = [MTLTextureDescriptor
            texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                         width:(NSUInteger) size
                                        height:(NSUInteger) size
                                     mipmapped:NO];
        texture_descriptor.usage =
            MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        texture_descriptor.storageMode =
            device.hasUnifiedMemory ? MTLStorageModeShared
                                    : MTLStorageModeManaged;
        texture = [device newTextureWithDescriptor:texture_descriptor];
        bytes_per_row = (size_t) size * 4U;
        total_bytes = bytes_per_row * (size_t) size;
        readback = [device newBufferWithLength:total_bytes
                                       options:MTLResourceStorageModeShared];
        if (!texture || !readback) {
            printf("METAL offscreen unavailable reason=no-resources\n");
            fflush(stdout);
            return 0;
        }
        command_buffer = [queue commandBuffer];
        pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = texture;
        pass.colorAttachments[0].loadAction = MTLLoadActionClear;
        pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1);
        encoder = [command_buffer renderCommandEncoderWithDescriptor:pass];
        [encoder setRenderPipelineState:pipeline];
        [encoder drawPrimitives:MTLPrimitiveTypeTriangleStrip
                    vertexStart:0
                    vertexCount:4];
        [encoder endEncoding];
        blit = [command_buffer blitCommandEncoder];
        [blit copyFromTexture:texture
                  sourceSlice:0
                  sourceLevel:0
                 sourceOrigin:MTLOriginMake(0, 0, 0)
                   sourceSize:MTLSizeMake((NSUInteger) size, (NSUInteger) size,
                                          1)
                     toBuffer:readback
            destinationOffset:0
       destinationBytesPerRow:bytes_per_row
     destinationBytesPerImage:total_bytes];
        [blit endEncoding];
        [command_buffer commit];
        [command_buffer waitUntilCompleted];
        if (command_buffer.status == MTLCommandBufferStatusError) {
            printf("METAL offscreen unavailable reason=%s\n",
                   command_buffer.error.localizedDescription.UTF8String);
            fflush(stdout);
            return 0;
        }
        bgra = (const uint8_t *) readback.contents;
        rgba = (uint8_t *) calloc(total_bytes, 1);
        if (!bgra || !rgba) {
            printf("METAL offscreen unavailable reason=readback\n");
            fflush(stdout);
            free(rgba);
            return 0;
        }
        for (i = 0; i < total_bytes; i += 4U) {
            rgba[i] = bgra[i + 2];
            rgba[i + 1] = bgra[i + 1];
            rgba[i + 2] = bgra[i];
            rgba[i + 3] = bgra[i + 3];
        }
        for (i = 0; i < total_bytes; i++) {
            hash ^= rgba[i];
            hash *= 1099511628211ULL;
        }
        for (y = 0; y < size; y += (size / 16 > 0 ? size / 16 : 1)) {
            for (x = 0; x < size; x += (size / 16 > 0 ? size / 16 : 1)) {
                const uint8_t *pixel = rgba + ((size_t) y * (size_t) size +
                                               (size_t) x) * 4U;
                unsigned int slot =
                    ((unsigned int) (pixel[0] >> 3) << 10) |
                    ((unsigned int) (pixel[1] >> 3) << 5) |
                    ((unsigned int) (pixel[2] >> 3));
                if (!seen[slot]) {
                    seen[slot] = 1;
                    colors++;
                }
            }
        }
        for (y = 0; y < 2; y++) {
            for (x = 0; x < 2; x++) {
                const uint8_t *pixel =
                    rgba + ((size_t) (y * size / 2 + size / 4) *
                            (size_t) size +
                            (size_t) (x * size / 2 + size / 4)) * 4U;
                if (pixel[0] > 200 && pixel[1] < 40 && pixel[2] < 40) {
                    red_quadrants++;
                } else if (pixel[0] < 40 && pixel[1] > 200 &&
                           pixel[2] < 40) {
                    green_quadrants++;
                } else if (pixel[0] < 40 && pixel[1] < 40 &&
                           pixel[2] > 200) {
                    blue_quadrants++;
                } else if (pixel[0] > 200 && pixel[1] > 200 &&
                           pixel[2] > 200) {
                    white_quadrants++;
                }
            }
        }
        quadrants = (unsigned int) (red_quadrants + green_quadrants +
                                    blue_quadrants + white_quadrants);
        if (red_quadrants != 1 || green_quadrants != 1 ||
            blue_quadrants != 1 || white_quadrants != 1 || colors < 4) {
            printf("METAL offscreen failed reason=flat-readback colors=%d "
                   "quadrants=%u red=%d green=%d blue=%d white=%d\n",
                   colors, quadrants, red_quadrants, green_quadrants,
                   blue_quadrants, white_quadrants);
            fflush(stdout);
            free(rgba);
            return 0;
        }
        if (path && path[0]) {
            if (!nui_write_rgba_png(rgba, size, size, path)) {
                printf("METAL offscreen failed reason=png-write path=%s\n",
                       path);
                fflush(stdout);
                free(rgba);
                return 0;
            }
        }
        printf("METAL offscreen ok=1 device=%s size=%dx%d quadrants=%u "
               "colors=%d hash=%016llx png=%s\n",
               device.name.UTF8String, size, size, quadrants, colors, hash,
               path && path[0] ? path : "none");
        fflush(stdout);
        free(rgba);
        return 1;
    }
}

const char *nu_present_backend_name(void) {
    if (g_present_backend == NU_PRESENT_METAL) return "metal";
    if (g_present_backend == NU_PRESENT_COREGRAPHICS) return "coregraphics";
    return "metal-pending";
}

const char *nu_present_backend_reason(void) {
    return g_present_reason;
}

static NSAccessibilityRole nui_a11y_role_for(NSString *role) {
    if ([role isEqualToString:@"button"]) return NSAccessibilityButtonRole;
    if ([role isEqualToString:@"textbox"]) return NSAccessibilityTextFieldRole;
    if ([role isEqualToString:@"checkbox"]) return NSAccessibilityCheckBoxRole;
    if ([role isEqualToString:@"progressbar"])
        return NSAccessibilityProgressIndicatorRole;
    if ([role isEqualToString:@"grid"]) return NSAccessibilityGridRole;
    if ([role isEqualToString:@"list"]) return NSAccessibilityListRole;
    if ([role isEqualToString:@"text"]) return NSAccessibilityStaticTextRole;
    if ([role isEqualToString:@"separator"]) return NSAccessibilitySplitterRole;
    return NSAccessibilityGroupRole;
}

static NSRect nui_a11y_slice(NSRect parent, NSUInteger index, NSUInteger count) {
    CGFloat height;
    CGFloat y;
    if (count < 1) count = 1;
    height = parent.size.height / (CGFloat) count;
    if (height < 1) height = 1;
    y = parent.origin.y + height * (CGFloat) index;
    return NSMakeRect(parent.origin.x + 4, y + 2,
                      MAX(parent.size.width - 8, 1), MAX(height - 4, 1));
}

static NSRect nui_a11y_screen_rect(NSView *view, NSRect local) {
    NSRect window_rect;
    if (!view || !view.window) return local;
    window_rect = [view convertRect:local toView:nil];
    return [view.window convertRectToScreen:window_rect];
}

static NSAccessibilityElement *nui_a11y_build_node(
    NSDictionary *node, NSView *view, NSRect local_frame, NSRect parent_frame,
    id parent) {
    NSString *role;
    NSString *label;
    NSString *hint;
    NSString *path;
    NSString *value;
    NSAccessibilityElement *element;
    NSArray *children;
    NSMutableArray *built;
    NSUInteger i;
    NSRect parent_space;

    role = [node[@"role"] isKindOfClass:[NSString class]] ? node[@"role"] : @"group";
    label = [node[@"label"] isKindOfClass:[NSString class]] ? node[@"label"] : @"";
    hint = [node[@"hint"] isKindOfClass:[NSString class]] ? node[@"hint"] : nil;
    path = [node[@"path"] isKindOfClass:[NSString class]] ? node[@"path"] : @"";
    value = [node[@"value"] isKindOfClass:[NSString class]] ? node[@"value"] : nil;
    if (!value &&
        ([role isEqualToString:@"textbox"] || [role isEqualToString:@"progressbar"])) {
        value = label;
    }

    element = [NSAccessibilityElement
        accessibilityElementWithRole:nui_a11y_role_for(role)
                               frame:local_frame
                               label:label
                              parent:parent];
    if (!element) return nil;
    parent_space = local_frame;
    if (parent_frame.size.width > 0 || parent_frame.size.height > 0) {
        parent_space = NSMakeRect(
            local_frame.origin.x - parent_frame.origin.x,
            local_frame.origin.y - parent_frame.origin.y,
            local_frame.size.width, local_frame.size.height);
    }
    element.accessibilityFrameInParentSpace = parent_space;
    element.accessibilityFrame = nui_a11y_screen_rect(view, local_frame);
    if (hint.length > 0) element.accessibilityHelp = hint;
    if (value.length > 0) element.accessibilityValue = value;
    if (path.length > 0) element.accessibilityIdentifier = path;

    children = [node[@"children"] isKindOfClass:[NSArray class]] ? node[@"children"] : @[];
    built = [NSMutableArray arrayWithCapacity:children.count];
    for (i = 0; i < children.count; i++) {
        NSDictionary *child_node = [children[i] isKindOfClass:[NSDictionary class]]
                                       ? children[i]
                                       : nil;
        NSRect child_frame;
        NSAccessibilityElement *child;
        if (!child_node) continue;
        child_frame = nui_a11y_slice(local_frame, i, children.count);
        child = nui_a11y_build_node(child_node, view, child_frame, local_frame,
                                    element);
        if (!child) continue;
        [element accessibilityAddChildElement:child];
        [built addObject:child];
    }
    return element;
}

static void nui_a11y_rebuild(void) {
    NSString *json;
    NSData *data;
    NSError *error = nil;
    id object;
    NSDictionary *root;
    NSArray *children;
    NSMutableArray *built;
    NSRect frame;
    NSUInteger i;

    g_a11y_children = nil;
    g_a11y_root_label = nil;
    g_a11y_root_hint = nil;
    if (!g_a11y_json[0]) return;
    json = [NSString stringWithUTF8String:g_a11y_json];
    if (!json) {
        fprintf(stderr, "[NaxUI] a11y JSON is not valid UTF-8\n");
        return;
    }
    data = [json dataUsingEncoding:NSUTF8StringEncoding];
    object = [NSJSONSerialization JSONObjectWithData:data options:0 error:&error];
    if (![object isKindOfClass:[NSDictionary class]]) {
        fprintf(stderr, "[NaxUI] a11y JSON parse failed: %s\n",
                error ? error.localizedDescription.UTF8String : "not-an-object");
        return;
    }
    root = (NSDictionary *) object;
    g_a11y_root_label =
        [root[@"label"] isKindOfClass:[NSString class]] ? root[@"label"] : @"NaxUI";
    g_a11y_root_hint =
        [root[@"hint"] isKindOfClass:[NSString class]] ? root[@"hint"] : nil;

    frame = g_view ? g_view.bounds : NSMakeRect(0, 0, 480, 620);
    children = [root[@"children"] isKindOfClass:[NSArray class]]
                   ? root[@"children"]
                   : @[];
    built = [NSMutableArray arrayWithCapacity:children.count];
    for (i = 0; i < children.count; i++) {
        NSDictionary *child_node =
            [children[i] isKindOfClass:[NSDictionary class]] ? children[i] : nil;
        NSAccessibilityElement *child;
        if (!child_node) continue;
        child = nui_a11y_build_node(child_node, g_view,
                                    nui_a11y_slice(frame, i, children.count),
                                    frame, g_view);
        if (child) [built addObject:child];
    }
    g_a11y_children = [built copy];
}

static void nui_publish_frame(void) {
    CGImageRef image;
    NSImage *ns_image;
    NSDictionary *hints;
    if (!g_view || !g_back.ctx) return;
    if (g_mtl_ready && !g_mtl_failed) {
        if (nui_metal_present()) return;
    }
    image = CGBitmapContextCreateImage(g_back.ctx);
    if (!image) return;
    ns_image = [[NSImage alloc] initWithCGImage:image
                                         size:NSMakeSize(g_back.logical_width,
                                                         g_back.logical_height)];
    CGImageRelease(image);
    g_view.nuiImage = ns_image;
    hints = @{NSImageHintInterpolation : @(NSImageInterpolationNone)};
    (void) hints;
    [g_view setNeedsDisplay:YES];
    [g_view displayIfNeeded];
    g_present_frames++;
    g_present_backend = NU_PRESENT_COREGRAPHICS;
}

@implementation NaxUIView

- (BOOL)isFlipped {
    return YES;
}

- (BOOL)acceptsFirstResponder {
    return YES;
}

- (BOOL)isAccessibilityElement {
    return YES;
}

- (NSAccessibilityRole)accessibilityRole {
    return NSAccessibilityGroupRole;
}

- (NSString *)accessibilityLabel {
    return g_a11y_root_label ? g_a11y_root_label : @"NaxUI";
}

- (NSString *)accessibilityHelp {
    return g_a11y_root_hint;
}

- (NSArray *)accessibilityChildren {
    return g_a11y_children ? g_a11y_children : @[];
}

- (BOOL)becomeFirstResponder {
    if (self.inputContext) [self.inputContext activate];
    return YES;
}

- (BOOL)resignFirstResponder {
    if (self.inputContext) [self.inputContext deactivate];
    nui_clear_preedit();
    return [super resignFirstResponder];
}

- (void)drawRect:(NSRect)dirty_rect {
    (void) dirty_rect;
    if (g_present_backend == NU_PRESENT_METAL && self.layer == g_mtl_layer)
        return;
    [[NSColor blackColor] setFill];
    NSRectFill(self.bounds);
    if (!self.nuiImage) return;
    NSDictionary *hints = @{NSImageHintInterpolation : @(NSImageInterpolationNone)};
    [self.nuiImage
        drawInRect:self.bounds
          fromRect:NSMakeRect(0, 0, self.nuiImage.size.width,
                              self.nuiImage.size.height)
         operation:NSCompositingOperationCopy
          fraction:1.0
      respectFlipped:YES
               hints:hints];
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint point;
    NSUInteger flags = event.modifierFlags;
    int shift = (flags & NSEventModifierFlagShift) ? 1 : 0;
    int ctrl = ((flags & NSEventModifierFlagCommand) ||
                (flags & NSEventModifierFlagControl))
                   ? 1
                   : 0;
    int alt = (flags & NSEventModifierFlagOption) ? 1 : 0;
    [self.window makeFirstResponder:self];
    point = [self convertPoint:event.locationInWindow fromView:nil];
    nui_event_push_click((int) floor(point.x), (int) floor(point.y), shift,
                         ctrl, alt);
}

- (void)keyDown:(NSEvent *)event {
    NSTextInputContext *context;
    NSUInteger flags = event.modifierFlags;
    g_key_input_handled = 0;
#ifdef NAXUI_MACOS_TEST_CONTROL
    nui_test_log_key_down(event);
#endif
    if (flags & (NSEventModifierFlagCommand | NSEventModifierFlagControl)) {
        nui_handle_key_event(event);
        return;
    }
    context = self.inputContext;
    if (context && [context handleEvent:event]) return;
    if (g_key_input_handled) return;
    nui_handle_key_event(event);
}

- (void)insertText:(id)string replacementRange:(NSRange)replacementRange {
    NSString *text;
    const char *utf8;
    (void) replacementRange;
    g_key_input_handled = 1;
    if ([string isKindOfClass:[NSAttributedString class]]) {
        text = [(NSAttributedString *) string string];
    } else if ([string isKindOfClass:[NSString class]]) {
        text = (NSString *) string;
    } else {
        text = nil;
    }
    nui_clear_preedit();
    utf8 = text.length > 0 ? text.UTF8String : NULL;
    if (utf8 && utf8[0]) nui_event_push_text(utf8);
    nui_event_push_redraw();
#ifdef NAXUI_MACOS_TEST_CONTROL
    nui_test_emit_ime_state("commit", text);
#endif
}

- (void)doCommandBySelector:(SEL)selector {
    NSString *name = NSStringFromSelector(selector);
    int key = -1;
    int shift = 0;
    g_key_input_handled = 1;

    if ([name isEqualToString:@"deleteBackward:"]) key = 8;
    else if ([name isEqualToString:@"deleteForward:"]) key = 1007;
    else if ([name isEqualToString:@"insertNewline:"] ||
             [name isEqualToString:@"insertNewlineIgnoringFieldEditor:"])
        key = 13;
    else if ([name isEqualToString:@"insertTab:"]) key = 9;
    else if ([name isEqualToString:@"insertBacktab:"]) {
        key = 9;
        shift = 1;
    } else if ([name isEqualToString:@"moveLeft:"]) key = 1001;
    else if ([name isEqualToString:@"moveLeftAndModifySelection:"]) {
        key = 1001;
        shift = 1;
    } else if ([name isEqualToString:@"moveRight:"]) key = 1002;
    else if ([name isEqualToString:@"moveRightAndModifySelection:"]) {
        key = 1002;
        shift = 1;
    } else if ([name isEqualToString:@"moveUp:"]) key = 1005;
    else if ([name isEqualToString:@"moveDown:"]) key = 1006;
    else if ([name isEqualToString:@"scrollPageUp:"] ||
             [name isEqualToString:@"pageUp:"])
        key = 1008;
    else if ([name isEqualToString:@"scrollPageDown:"] ||
             [name isEqualToString:@"pageDown:"])
        key = 1009;
    else if ([name isEqualToString:@"moveToBeginningOfDocument:"] ||
             [name isEqualToString:@"moveToBeginningOfLine:"] ||
             [name isEqualToString:@"scrollToBeginningOfDocument:"])
        key = 1003;
    else if ([name isEqualToString:@"moveToEndOfDocument:"] ||
             [name isEqualToString:@"moveToEndOfLine:"] ||
             [name isEqualToString:@"scrollToEndOfDocument:"])
        key = 1004;
    else if ([name isEqualToString:@"cancelOperation:"]) {
        if (g_preedit_active) {
            nui_clear_preedit();
#ifdef NAXUI_MACOS_TEST_CONTROL
            nui_test_emit_ime_state("cancel", nil);
#endif
        } else {
            nui_event_push_key(27, 0, 0, 0);
        }
        return;
    }
    if (key >= 0) nui_event_push_key(key, shift, 0, 0);
}

- (void)setMarkedText:(id)string selectedRange:(NSRange)selectedRange
    replacementRange:(NSRange)replacementRange {
    NSString *text;
    (void) replacementRange;
    g_key_input_handled = 1;
    if ([string isKindOfClass:[NSAttributedString class]]) {
        text = [(NSAttributedString *) string string];
    } else if ([string isKindOfClass:[NSString class]]) {
        text = (NSString *) string;
    } else {
        text = nil;
    }
    nui_set_preedit(text, selectedRange);
}

- (void)unmarkText {
    nui_clear_preedit();
#ifdef NAXUI_MACOS_TEST_CONTROL
    nui_test_emit_ime_state("cancel", nil);
#endif
}

- (NSRange)selectedRange {
    if (!g_preedit_active) return NSMakeRange(0, 0);
    return NSMakeRange((NSUInteger) g_preedit_caret_utf16, 0);
}

- (NSRange)markedRange {
    if (!g_preedit_active) return NSMakeRange(NSNotFound, 0);
    return NSMakeRange(0, (NSUInteger) g_preedit_utf16_len);
}

- (BOOL)hasMarkedText {
    return g_preedit_active ? YES : NO;
}

- (NSAttributedString *)attributedSubstringForProposedRange:(NSRange)range
    actualRange:(NSRangePointer)actualRange {
    NSString *text;
    NSRange available;
    NSRange clipped;
    if (!g_preedit_active) return nil;
    text = [NSString stringWithUTF8String:g_preedit_text];
    if (!text) return nil;
    available = NSMakeRange(0, text.length);
    clipped = NSIntersectionRange(range, available);
    if (clipped.length == 0) return nil;
    if (actualRange) *actualRange = clipped;
    return [[NSAttributedString alloc]
        initWithString:[text substringWithRange:clipped]];
}

- (NSArray<NSAttributedStringKey> *)validAttributesForMarkedText {
    return @[];
}

- (NSRect)firstRectForCharacterRange:(NSRange)range
    actualRange:(NSRangePointer)actualRange {
    NSRect local;
    NSRect window_rect;
    NSRect screen_rect;
    if (actualRange) *actualRange = range;
    if (!g_spot_set) return NSZeroRect;
    local = NSMakeRect((CGFloat) g_spot_x, (CGFloat) g_spot_y, 2.0, 18.0);
    if (!self.window) return local;
    window_rect = [self convertRect:local toView:nil];
    screen_rect = [self.window convertRectToScreen:window_rect];
    return screen_rect;
}

- (NSUInteger)characterIndexForPoint:(NSPoint)point {
    NSPoint window_point;
    NSPoint local;
    if (!self.window) return NSNotFound;
    window_point = [self.window convertPointFromScreen:point];
    local = [self convertPoint:window_point fromView:nil];
    if (NSPointInRect(local, self.bounds)) return 0;
    return NSNotFound;
}

- (void)scrollWheel:(NSEvent *)event {
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    double delta = event.scrollingDeltaY;
    int amount;
    if (event.hasPreciseScrollingDeltas) {
        amount = (int) lround(delta * 4.0);
    } else {
        amount = (int) lround(delta * 40.0);
    }
    if (amount == 0) amount = (delta > 0) ? 40 : -40;
    nui_event_push_scroll((int) floor(point.x), (int) floor(point.y),
                          amount);
}

@end

@interface NaxUIDelegate : NSObject <NSWindowDelegate, NSApplicationDelegate>
@end

@implementation NaxUIDelegate

- (BOOL)windowShouldClose:(NSWindow *)sender {
    (void) sender;
    nui_event_push_close();
    return NO;
}

- (void)windowDidResize:(NSNotification *)notification {
    (void) notification;
    if (!g_view) return;
    NSRect bounds = g_view.bounds;
    nui_event_push_resize((int) lround(NSWidth(bounds)),
                          (int) lround(NSHeight(bounds)));
}

- (void)windowDidChangeBackingProperties:(NSNotification *)notification {
    (void) notification;
    nui_refresh_backing_scale();
}

- (void)windowDidBecomeKey:(NSNotification *)notification {
    (void) notification;
    if (g_view.inputContext) [g_view.inputContext activate];
}

- (void)windowDidResignKey:(NSNotification *)notification {
    (void) notification;
    if (g_view.inputContext) [g_view.inputContext deactivate];
    nui_clear_preedit();
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:
    (NSApplication *)sender {
    (void) sender;
    return NO;
}

@end

static void nui_prepare_app(void) {
    NSString *app_name;
    NSMenu *main_menu;
    NSMenuItem *app_item;
    NSMenu *app_menu;
    NSMenuItem *quit_item;

    if (g_app) return;
    g_app = [NSApplication sharedApplication];
    [g_app setActivationPolicy:NSApplicationActivationPolicyRegular];
    g_delegate = [[NaxUIDelegate alloc] init];
    [g_app setDelegate:g_delegate];

    app_name = [[NSProcessInfo processInfo] processName];
    main_menu = [[NSMenu alloc] initWithTitle:@"Main"];
    app_item = [[NSMenuItem alloc] initWithTitle:app_name
                                          action:nil
                                   keyEquivalent:@""];
    [main_menu addItem:app_item];
    app_menu = [[NSMenu alloc] initWithTitle:app_name];
    quit_item = [[NSMenuItem alloc] initWithTitle:@"Quit"
                                           action:@selector(terminate:)
                                    keyEquivalent:@"q"];
    [app_menu addItem:quit_item];
    [app_item setSubmenu:app_menu];
    [g_app setMainMenu:main_menu];
    [g_app finishLaunching];
}

static void nui_refresh_backing_scale(void) {
    int scale;
    NSRect bounds;
    if (!g_window || !g_view) return;
    scale = (int) lround(g_window.backingScaleFactor);
    if (scale < 1) scale = 1;
    if (scale == g_pixel_scale) return;
    g_pixel_scale = scale;
    bounds = g_view.bounds;
    if (nui_surface_alloc(&g_back, (int) lround(NSWidth(bounds)),
                          (int) lround(NSHeight(bounds)), g_pixel_scale)) {
        nui_clip_reset();
        nui_event_push_redraw();
    }
}

static int nui_content_width(void) {
    return g_view ? (int) lround(NSWidth(g_view.bounds)) : 0;
}

static int nui_content_height(void) {
    return g_view ? (int) lround(NSHeight(g_view.bounds)) : 0;
}

static void nui_handle_key_event(NSEvent *event) {
    NSUInteger flags = event.modifierFlags;
    int shift = (flags & NSEventModifierFlagShift) ? 1 : 0;
    int command = (flags & NSEventModifierFlagCommand) ? 1 : 0;
    int control = (flags & NSEventModifierFlagControl) ? 1 : 0;
    int ctrl = (command || control) ? 1 : 0;
    int alt = (flags & NSEventModifierFlagOption) ? 1 : 0;
    unsigned short code = event.keyCode;
    NSString *characters;

    if (command || control) {
        NSString *plain = [event.charactersIgnoringModifiers lowercaseString];
        if ([plain isEqualToString:@"a"]) {
            nui_event_push_key(1010, shift, 1, alt);
            return;
        }
        if ([plain isEqualToString:@"c"]) {
            nui_event_push_key(1020, shift, 1, alt);
            return;
        }
        if ([plain isEqualToString:@"x"]) {
            nui_event_push_key(1021, shift, 1, alt);
            return;
        }
        if ([plain isEqualToString:@"v"]) {
            nui_event_push_key(1022, shift, 1, alt);
            return;
        }
    }

    switch (code) {
        case 51:
            nui_event_push_key(8, shift, ctrl, alt);
            return;
        case 48:
            nui_event_push_key(9, shift, ctrl, alt);
            return;
        case 36:
        case 76:
            nui_event_push_key(13, shift, ctrl, alt);
            return;
        case 53:
            if (g_preedit_active) {
                nui_clear_preedit();
#ifdef NAXUI_MACOS_TEST_CONTROL
                nui_test_emit_ime_state("cancel", nil);
#endif
                return;
            }
            nui_event_push_key(27, shift, ctrl, alt);
            return;
        case 117:
            nui_event_push_key(1007, shift, ctrl, alt);
            return;
        case 123:
            nui_event_push_key(1001, shift, ctrl, alt);
            return;
        case 124:
            nui_event_push_key(1002, shift, ctrl, alt);
            return;
        case 115:
            nui_event_push_key(1003, shift, ctrl, alt);
            return;
        case 119:
            nui_event_push_key(1004, shift, ctrl, alt);
            return;
        case 126:
            nui_event_push_key(1005, shift, ctrl, alt);
            return;
        case 125:
            nui_event_push_key(1006, shift, ctrl, alt);
            return;
        case 116:
            nui_event_push_key(1008, shift, ctrl, alt);
            return;
        case 121:
            nui_event_push_key(1009, shift, ctrl, alt);
            return;
        default:
            break;
    }

    characters = event.characters;
    if (characters.length == 0) return;
    if (command || control) return;
    const char *utf8 = characters.UTF8String;
    if (!utf8 || !utf8[0]) return;
    nui_event_push_text(utf8);
}

int nu_open(int width, int height, const char *title) {
    NSString *window_title;
    NSRect content_rect;
    NSWindowStyleMask style;
    nu_surface_t *surface;
    int metal_ready;

    if (width < 1) width = 480;
    if (height < 1) height = 620;
    nui_prepare_app();
    if (g_window) nu_close();

    content_rect = NSMakeRect(0, 0, width, height);
    style = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
            NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable;
    window_title = [NSString stringWithUTF8String:title ? title : "NaxUI"];
    if (!window_title) window_title = @"NaxUI";

    g_view = [[NaxUIView alloc] initWithFrame:content_rect];
    [g_view setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    g_window = [[NSWindow alloc] initWithContentRect:content_rect
                                           styleMask:style
                                             backing:NSBackingStoreBuffered
                                               defer:NO];
    if (!g_window) return 0;
    [g_window setTitle:window_title];
    [g_window setReleasedWhenClosed:NO];
    [g_window setRestorable:NO];
    [g_window setBackgroundColor:[NSColor blackColor]];
    [g_window setContentMinSize:NSMakeSize(240, 200)];
    [g_window setContentView:g_view];
    [g_window setContentSize:NSMakeSize(width, height)];
    [g_window setDelegate:g_delegate];
    [g_window center];

    g_pixel_scale = (int) lround(g_window.backingScaleFactor);
    if (g_pixel_scale < 1) g_pixel_scale = 1;
    surface = &g_back;
    if (!nui_surface_alloc(surface, width, height, g_pixel_scale)) {
        [g_window close];
        g_window = nil;
        g_view = nil;
        return 0;
    }
    metal_ready = nui_metal_init();
    if (metal_ready && g_mtl_layer) {
        g_mtl_layer.frame = g_view.bounds;
        g_mtl_layer.contentsScale = g_pixel_scale;
        [g_view setLayer:g_mtl_layer];
        [g_view setWantsLayer:YES];
    }
    g_snapshot = 0;
    nui_clip_reset();
    g_window_open = 1;
    [g_window makeKeyAndOrderFront:nil];
    [g_app activateIgnoringOtherApps:YES];
    [g_window makeFirstResponder:g_view];

    printf("[NaxUI] macOS Cocoa present-candidates=metal,coregraphics "
           "candidate=%s reason=%s\n",
           metal_ready ? "metal" : "coregraphics",
           g_present_reason[0] ? g_present_reason : "-");
    printf("[NaxUI] macOS window id=%ld content=%dx%d scale=%d\n",
           (long) g_window.windowNumber, nui_content_width(),
           nui_content_height(), g_pixel_scale);
    fflush(stdout);
    nui_test_init();
    return 1;
}

int nu_snapshot_begin(int width, int height) {
    if (width < 1 || height < 1) return 0;
    g_snapshot = 1;
    nui_clip_reset();
    if (!nui_surface_alloc(&g_snap, width, height, 1)) {
        g_snapshot = 0;
        return 0;
    }
    return 1;
}

int nu_snapshot_end(const char *path) {
    int status;
    if (!g_snapshot || !g_snap.ctx) return 1;
    status = nui_write_png(g_snap.ctx, path) ? 0 : 1;
    nui_surface_free(&g_snap);
    g_snapshot = 0;
    nui_clip_reset();
    return status;
}

void nu_clear(int width, int height, int rgb) {
    nu_surface_t *surface = nui_active_surface();
    CGFloat r;
    CGFloat g;
    CGFloat b;
    if (!surface) return;
    if (width > 0 && height > 0 &&
        (surface->logical_width != width || surface->logical_height != height)) {
        if (!nui_surface_alloc(surface, width, height,
                               g_snapshot ? 1 : g_pixel_scale)) {
            return;
        }
    }
    if (!surface->ctx) return;
    nui_unpack_rgb(rgb, &r, &g, &b);
    CGContextSaveGState(surface->ctx);
    CGContextSetBlendMode(surface->ctx, kCGBlendModeCopy);
    CGContextSetRGBFillColor(surface->ctx, r, g, b, 1.0);
    CGContextFillRect(surface->ctx,
                      CGRectMake(0, 0, surface->logical_width,
                                 surface->logical_height));
    CGContextRestoreGState(surface->ctx);
    nui_clip_reset();
}

void nu_rect(int x, int y, int width, int height, int rgb, int alpha,
             int radius) {
    nu_surface_t *surface = nui_active_surface();
    CGPathRef path;
    if (!surface || !surface->ctx || width <= 0 || height <= 0 || alpha <= 0)
        return;
    if (radius > width / 2) radius = width / 2;
    if (radius > height / 2) radius = height / 2;
    nui_clip_begin(surface->ctx);
    nui_set_fill(surface->ctx, rgb, alpha);
    if (radius <= 0) {
        CGContextFillRect(surface->ctx,
                          CGRectMake(x, y, width, height));
    } else {
        path = CGPathCreateWithRoundedRect(
            CGRectMake(x, y, width, height), radius, radius, NULL);
        if (path) {
            CGContextAddPath(surface->ctx, path);
            CGContextFillPath(surface->ctx);
            CGPathRelease(path);
        }
    }
    CGContextRestoreGState(surface->ctx);
}

void nu_stroke(int x, int y, int width, int height, int rgb, int alpha,
               int radius, int line_width) {
    nu_surface_t *surface = nui_active_surface();
    CGRect rect;
    CGPathRef path;
    CGColorRef color;
    double inset;
    if (!surface || !surface->ctx || width <= 0 || height <= 0 || alpha <= 0)
        return;
    if (line_width < 1) line_width = 1;
    inset = line_width * 0.5;
    rect = CGRectMake(x + inset, y + inset, width - line_width,
                      height - line_width);
    if (rect.size.width <= 0 || rect.size.height <= 0) return;
    if (radius < 0) radius = 0;
    radius -= (int) floor(inset);
    if (radius < 0) radius = 0;
    if (radius > rect.size.width / 2) radius = (int) rect.size.width / 2;
    if (radius > rect.size.height / 2) radius = (int) rect.size.height / 2;
    nui_clip_begin(surface->ctx);
    nui_set_fill(surface->ctx, rgb, alpha);
    color = CGColorCreateGenericRGB(((rgb >> 16) & 0xff) / 255.0,
                                    ((rgb >> 8) & 0xff) / 255.0,
                                    (rgb & 0xff) / 255.0, alpha / 255.0);
    CGContextSetStrokeColorWithColor(surface->ctx, color);
    CGColorRelease(color);
    CGContextSetLineWidth(surface->ctx, line_width);
    path = CGPathCreateWithRoundedRect(rect, radius, radius, NULL);
    if (path) {
        CGContextAddPath(surface->ctx, path);
        CGContextStrokePath(surface->ctx);
        CGPathRelease(path);
    }
    CGContextRestoreGState(surface->ctx);
}

void nu_line(int x1, int y1, int x2, int y2, int rgb, int alpha,
             int width) {
    nu_surface_t *surface = nui_active_surface();
    CGColorRef color;
    if (!surface || !surface->ctx || alpha <= 0) return;
    if (width < 1) width = 1;
    nui_clip_begin(surface->ctx);
    nui_set_fill(surface->ctx, rgb, alpha);
    color = CGColorCreateGenericRGB(((rgb >> 16) & 0xff) / 255.0,
                                    ((rgb >> 8) & 0xff) / 255.0,
                                    (rgb & 0xff) / 255.0, alpha / 255.0);
    CGContextSetStrokeColorWithColor(surface->ctx, color);
    CGColorRelease(color);
    CGContextSetLineWidth(surface->ctx, width);
    CGContextSetLineCap(surface->ctx, kCGLineCapRound);
    CGContextMoveToPoint(surface->ctx, x1, y1);
    CGContextAddLineToPoint(surface->ctx, x2, y2);
    CGContextStrokePath(surface->ctx);
    CGContextRestoreGState(surface->ctx);
}

void nu_text(int x, int y, const char *text, int size, int bold, int rgb,
             int alpha) {
    nu_surface_t *surface = nui_active_surface();
    CTLineRef line;
    CGFloat ascent;
    if (!surface || !surface->ctx || !text || !text[0] || alpha <= 0) return;
    line = nui_make_line(text, size, bold, &ascent);
    if (!line) return;
    nui_clip_begin(surface->ctx);
    nui_set_fill(surface->ctx, rgb, alpha);
    CGContextSetTextMatrix(surface->ctx, CGAffineTransformMakeScale(1, -1));
    CGContextSetTextPosition(surface->ctx, x, y + ascent);
    CTLineDraw(line, surface->ctx);
    CGContextRestoreGState(surface->ctx);
    CFRelease(line);
}

int nu_measure_text(const char *text, int size, int bold) {
    CTLineRef line;
    CGFloat ascent;
    CGFloat descent;
    CGFloat leading;
    double width;
    if (!text || !text[0] || size <= 0) return 0;
    line = nui_make_line(text, size, bold, &ascent);
    if (!line) return 0;
    width = CTLineGetTypographicBounds(line, &ascent, &descent, &leading);
    CFRelease(line);
    if (width < 0) return 0;
    return (int) ceil(width);
}

void nu_push_clip(int x, int y, int width, int height) {
    CGRect next;
    CGRect add;
    if (g_clip_depth >= NU_CLIP_MAX) return;
    next = nui_current_clip();
    add = CGRectMake(x, y, width, height);
    next = CGRectIntersection(next, add);
    if (CGRectIsNull(next)) next = CGRectMake(0, 0, 0, 0);
    g_clip[g_clip_depth] = next;
    g_clip_depth++;
}

void nu_pop_clip(void) {
    if (g_clip_depth > 0) g_clip_depth--;
}

void nu_present(void) {
    if (g_snapshot || !g_window || !g_view) return;
    nui_publish_frame();
}

static void nui_pump_events(void) {
    int drained = 0;
    if (!g_app) return;
    while (drained < 64 && g_queue_count < NU_EVENT_QUEUE - 8) {
        NSEvent *event = [g_app nextEventMatchingMask:NSEventMaskAny
                                            untilDate:[NSDate distantPast]
                                               inMode:NSDefaultRunLoopMode
                                              dequeue:YES];
        if (!event) break;
        [g_app sendEvent:event];
        drained++;
    }
}

int nu_poll(void) {
    if (g_queue_count == 0) nui_pump_events();
    if (g_queue_count == 0) {
        nui_test_pump();
        nui_pump_events();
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
    if (!g_snapshot) {
        if (nui_surface_alloc(&g_back, width, height, g_pixel_scale)) {
            nui_clip_reset();
        }
    }
}

void nu_set_a11y_json(const char *json) {
    size_t length;
    if (!json) return;
    length = strlen(json);
    if (length >= sizeof(g_a11y_json)) {
        g_a11y_json[0] = 0;
        g_a11y_children = nil;
        g_a11y_root_label = nil;
        g_a11y_root_hint = nil;
        fprintf(stderr, "[NaxUI] a11y JSON exceeded %lu bytes\n",
                (unsigned long) sizeof(g_a11y_json));
        return;
    }
    memcpy(g_a11y_json, json, length + 1);
    nui_a11y_rebuild();
    if (g_view) {
        NSAccessibilityPostNotification(g_view,
                                       NSAccessibilityLayoutChangedNotification);
    }
}

void nu_set_a11y_selection(const char *path, int byte_anchor, int byte_caret,
                           int active) {
    (void) path;
    (void) byte_anchor;
    (void) byte_caret;
    (void) active;
}

int nu_a11y_selftest(void) {
    static const char *json =
        "{\"path\":\"0\",\"role\":\"group\",\"label\":\"根\","
        "\"hint\":\"根提示\",\"actionable\":false,\"children\":["
        "{\"path\":\"0.0\",\"role\":\"group\",\"label\":\"卡片\","
        "\"hint\":\"组\",\"actionable\":false,\"children\":["
        "{\"path\":\"0.0.0\",\"role\":\"textbox\",\"label\":\"名字\","
        "\"hint\":\"输入名字\",\"actionable\":true,\"children\":[]}]},"
        "{\"path\":\"0.1\",\"role\":\"button\",\"label\":\"打开\","
        "\"hint\":\"点击\",\"actionable\":true,\"children\":[]}]}";
    @autoreleasepool {
        NSAccessibilityElement *first;
        NSAccessibilityElement *nested;
        NSAccessibilityElement *second;
        id<NSAccessibility> first_element;
        id<NSAccessibility> nested_element;
        id<NSAccessibility> second_element;
        NSString *root_label;
        NSString *role0 = nil;
        NSString *label0 = nil;
        NSString *nested_role = nil;
        NSString *nested_value = nil;
        NSUInteger nested_count = 0;
        int ok;

        nu_set_a11y_json(json);
        root_label = g_a11y_root_label;
        ok = g_a11y_children.count == 2 &&
             [g_a11y_root_label isEqualToString:@"根"] &&
             [g_a11y_root_hint isEqualToString:@"根提示"];
        if (ok) {
            first = g_a11y_children[0];
            second = g_a11y_children[1];
            first_element = first;
            second_element = second;
            ok = [first_element.accessibilityRole
                      isEqualToString:NSAccessibilityGroupRole] &&
                 [first_element.accessibilityLabel isEqualToString:@"卡片"] &&
                 [first_element.accessibilityHelp isEqualToString:@"组"] &&
                 first_element.accessibilityChildren.count == 1 &&
                 [second_element.accessibilityRole
                     isEqualToString:NSAccessibilityButtonRole] &&
                 [second_element.accessibilityLabel isEqualToString:@"打开"] &&
                 [second_element.accessibilityHelp isEqualToString:@"点击"];
            if (ok) {
                nested = first_element.accessibilityChildren[0];
                nested_element = nested;
                ok = [nested_element.accessibilityRole
                          isEqualToString:NSAccessibilityTextFieldRole] &&
                     [nested_element.accessibilityLabel isEqualToString:@"名字"] &&
                     [nested_element.accessibilityHelp isEqualToString:@"输入名字"] &&
                     [nested_element.accessibilityValue isEqualToString:@"名字"];
            }
        }
        if (g_a11y_children.count > 0) {
            id<NSAccessibility> element0 = g_a11y_children[0];
            role0 = element0.accessibilityRole;
            label0 = element0.accessibilityLabel;
            nested_count = element0.accessibilityChildren.count;
            if (nested_count > 0) {
                id<NSAccessibility> child0 = element0.accessibilityChildren[0];
                nested_role = child0.accessibilityRole;
                nested_value = [child0.accessibilityValue isKindOfClass:
                                    [NSString class]]
                                   ? (NSString *) child0.accessibilityValue
                                   : nil;
            }
        }
        printf("A11Y selftest ok=%d count=%lu root-label=%s "
               "child0-role=%s child0-label=%s child0-children=%lu "
               "nested-role=%s nested-value=%s\n",
               ok ? 1 : 0, (unsigned long) g_a11y_children.count,
               root_label ? root_label.UTF8String : "",
               role0 ? role0.UTF8String : "",
               label0 ? label0.UTF8String : "", (unsigned long) nested_count,
               nested_role ? nested_role.UTF8String : "",
               nested_value ? nested_value.UTF8String : "");
        fflush(stdout);
        nu_set_a11y_json("");
        return ok ? 1 : 0;
    }
}

int nu_ime_selftest(void) {
    @autoreleasepool {
        NaxUIView *view = [[NaxUIView alloc] initWithFrame:NSMakeRect(0, 0, 480, 620)];
        NSRange marked;
        NSRange selected;
        int committed_event = 0;
        int ok;

        g_queue_head = 0;
        g_queue_tail = 0;
        g_queue_count = 0;
        nui_event_clear(&g_current);
        nui_clear_preedit();

        [view setMarkedText:@"にほん"
               selectedRange:NSMakeRange(2, 0)
            replacementRange:NSMakeRange(NSNotFound, 0)];
        marked = [view markedRange];
        selected = [view selectedRange];
        ok = nu_preedit_active() == 1 &&
             strcmp(nu_preedit_text(), "にほん") == 0 &&
             nu_preedit_caret() == 6 && g_preedit_utf16_len == 3 &&
             g_preedit_caret_utf16 == 2 && [view hasMarkedText] &&
             marked.location == 0 && marked.length == 3 &&
             selected.location == 2 && selected.length == 0;

        [view unmarkText];
        ok = ok && nu_preedit_active() == 0 && nu_preedit_text()[0] == 0 &&
             ![view hasMarkedText] && [view markedRange].location == NSNotFound;

        [view setMarkedText:@"かな"
               selectedRange:NSMakeRange(1, 0)
            replacementRange:NSMakeRange(NSNotFound, 0)];
        ok = ok && nu_preedit_active() == 1 && nu_preedit_caret() == 3 &&
             g_preedit_caret_utf16 == 1;
        [view insertText:@"日本" replacementRange:NSMakeRange(NSNotFound, 0)];
        ok = ok && nu_preedit_active() == 0 && nu_preedit_text()[0] == 0 &&
             ![view hasMarkedText];
        while (g_queue_count > 0) {
            nu_event_t event = g_queue[g_queue_head];
            g_queue_head = (g_queue_head + 1) % NU_EVENT_QUEUE;
            g_queue_count--;
            if (event.code == 4 && strcmp(event.text, "日本") == 0) {
                committed_event = 1;
            }
        }
        ok = ok && committed_event;
        printf("IME selftest ok=%d mark-text=にほん mark-bytes=6 "
               "mark-utf16=3 commit=日本 commit-event=%d cancel=1\n",
               ok ? 1 : 0, committed_event);
        fflush(stdout);
        return ok ? 1 : 0;
    }
}

void nu_set_clipboard(const char *text) {
    if (!text) return;
    @autoreleasepool {
        NSString *value = [NSString stringWithUTF8String:text];
        NSPasteboard *pasteboard = [NSPasteboard generalPasteboard];
        if (!value) return;
        [pasteboard clearContents];
        [pasteboard setString:value forType:NSPasteboardTypeString];
    }
}

void nu_request_paste(void) {
    @autoreleasepool {
        NSString *value = [[NSPasteboard generalPasteboard]
            stringForType:NSPasteboardTypeString];
        if (value.length > 0) nui_event_push_paste(value.UTF8String);
    }
}

int nu_preedit_active(void) { return g_preedit_active; }
const char *nu_preedit_text(void) { return g_preedit_text; }
int nu_preedit_caret(void) { return g_preedit_caret; }
void nu_set_spot(int x, int y) {
    g_spot_x = x;
    g_spot_y = y;
    g_spot_set = 1;
    if (g_view && g_view.inputContext) {
        [g_view.inputContext invalidateCharacterCoordinates];
    }
}
void nu_preedit_draw(int x, int y, int size, int caret_x, int text_w) {
    if (!g_preedit_active || !g_preedit_text[0] || size < 1) return;
    nu_text(x, y, g_preedit_text, size, 0, 0xF4F4F5, 255);
    if (text_w > 0) {
        nu_line(x, y + size + 3, x + text_w, y + size + 3, 0x8B8B93, 255, 1);
    }
    nu_line(x + caret_x, y, x + caret_x, y + size + 3, 0xF4F4F5, 255, 1);
}
void nu_preedit_reset(void) {
    if (g_view && g_view.inputContext) {
        [g_view.inputContext discardMarkedText];
    }
    nui_clear_preedit();
}

void nu_close(void) {
    if (g_view && g_view.inputContext) [g_view.inputContext deactivate];
    nui_metal_shutdown();
    if (g_window) {
        [g_window setDelegate:nil];
        [g_window orderOut:nil];
        [g_window close];
    }
    g_window = nil;
    g_view = nil;
    g_window_open = 0;
    nui_surface_free(&g_back);
    nui_surface_free(&g_snap);
    g_snapshot = 0;
    nui_clip_reset();
    g_queue_head = 0;
    g_queue_tail = 0;
    g_queue_count = 0;
    nui_event_clear(&g_current);
    g_preedit_active = 0;
    g_preedit_text[0] = 0;
    g_preedit_caret = 0;
    g_preedit_caret_utf16 = 0;
    g_preedit_utf16_len = 0;
    g_spot_x = 0;
    g_spot_y = 0;
    g_spot_set = 0;
    g_key_input_handled = 0;
    for (int i = 0; i < g_font_count; i++) {
        if (g_fonts[i]) CFRelease(g_fonts[i]);
        g_fonts[i] = NULL;
    }
    g_font_count = 0;
#ifdef NAXUI_MACOS_TEST_CONTROL
    if (g_control) {
        fclose(g_control);
        g_control = NULL;
    }
#endif
}

#ifdef NAXUI_MACOS_TEST_CONTROL
static void nui_test_emit_state(const char *label) {
    const char *reason = g_present_reason[0] ? g_present_reason : "-";
    printf("SMOKE state label=%s content=%dx%d pixels=%dx%d scale=%d "
           "framebuffer=%016llx colors=%d render=%s present-frames=%d "
           "metal-frames=%d reason=%s\n",
           label ? label : "state", nui_content_width(), nui_content_height(),
           g_back.ctx ? (int) CGBitmapContextGetWidth(g_back.ctx) : 0,
           g_back.ctx ? (int) CGBitmapContextGetHeight(g_back.ctx) : 0,
           g_pixel_scale, nui_framebuffer_hash(), nui_framebuffer_colors(),
           nu_present_backend_name(), g_present_frames, g_metal_frames, reason);
    fflush(stdout);
}

static void nui_test_emit_native_a11y(const char *tag) {
    NSArray *children = g_view ? g_view.accessibilityChildren : @[];
    NSString *root_label = g_view ? g_view.accessibilityLabel : @"";
    NSString *hint = g_view ? g_view.accessibilityHelp : nil;
    NSUInteger i;
    printf("SMOKE a11y-native label=%s count=%lu root-role=%s root-label=%s "
           "root-hint=%s\n",
           tag ? tag : "state",
           (unsigned long) children.count,
           g_view ? g_view.accessibilityRole.UTF8String : "",
           root_label ? root_label.UTF8String : "",
           hint ? hint.UTF8String : "");
    for (i = 0; i < children.count && i < 12; i++) {
        id child = children[i];
        if (![child conformsToProtocol:@protocol(NSAccessibility)]) continue;
        id<NSAccessibility> element = child;
        NSString *role = [element accessibilityRole];
        NSString *child_label = [element accessibilityLabel];
        NSString *child_hint = [element accessibilityHelp];
        id raw_value = [element accessibilityValue];
        NSString *value = [raw_value isKindOfClass:[NSString class]]
                              ? (NSString *) raw_value
                              : raw_value ? [raw_value description] : @"";
        NSString *identifier = [element accessibilityIdentifier];
        NSArray *nested = [element accessibilityChildren];
        printf("SMOKE a11y-native child%lu role=%s label=%s hint=%s "
               "value=%s id=%s children=%lu\n",
               (unsigned long) i, role ? role.UTF8String : "",
               child_label ? child_label.UTF8String : "",
               child_hint ? child_hint.UTF8String : "",
               value ? value.UTF8String : "",
               identifier ? identifier.UTF8String : "",
               (unsigned long) nested.count);
    }
    fflush(stdout);
}

static void nui_test_post_mouse_click(int x, int y) {
    NSPoint location;
    NSEvent *event;
    if (!g_window) return;
    location = NSMakePoint(x, nui_content_height() - y);
    event = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown
                              location:location
                         modifierFlags:0
                             timestamp:[[NSProcessInfo processInfo] systemUptime]
                            windowNumber:g_window.windowNumber
                                 context:nil
                             eventNumber:(NSInteger) g_test_event_number++
                              clickCount:1
                                pressure:1.0];
    [g_app postEvent:event atStart:NO];
}

static void nui_test_post_text(const char *text) {
    NSString *characters;
    NSEvent *event;
    if (!g_window || !text || !text[0]) return;
    characters = [NSString stringWithUTF8String:text];
    if (!characters) return;
    event = [NSEvent keyEventWithType:NSEventTypeKeyDown
                             location:NSMakePoint(0, 0)
                        modifierFlags:0
                            timestamp:[[NSProcessInfo processInfo] systemUptime]
                           windowNumber:g_window.windowNumber
                              context:nil
                           characters:characters
          charactersIgnoringModifiers:characters
                          isARepeat:NO
                            keyCode:0];
    // NSApplication normalizes a posted synthetic key event from keyCode, so
    // multi-character test strings would collapse to the keyCode's character.
    // Deliver the real NSEvent directly to the view for deterministic text
    // injection; interactive smoke runs also use System Events for OS input.
    [g_view keyDown:event];
}

static void nui_test_post_exact_text(const char *text) {
    if (!text || !text[0]) return;
    nui_event_push_text(text);
}

static void nui_test_post_named_key(const char *name) {
    unsigned short key_code = 0;
    NSString *characters = @"";
    NSEvent *event;
    if (!g_window || !name) return;
    if (strcmp(name, "backspace") == 0) {
        key_code = 51;
    } else if (strcmp(name, "tab") == 0) {
        key_code = 48;
    } else if (strcmp(name, "enter") == 0) {
        key_code = 36;
    } else if (strcmp(name, "escape") == 0) {
        key_code = 53;
    } else if (strcmp(name, "delete") == 0) {
        key_code = 117;
    } else if (strcmp(name, "left") == 0) {
        key_code = 123;
    } else if (strcmp(name, "right") == 0) {
        key_code = 124;
    } else if (strcmp(name, "home") == 0) {
        key_code = 115;
    } else if (strcmp(name, "end") == 0) {
        key_code = 119;
    } else if (strcmp(name, "up") == 0) {
        key_code = 126;
    } else if (strcmp(name, "down") == 0) {
        key_code = 125;
    } else if (strcmp(name, "pageup") == 0) {
        key_code = 116;
    } else if (strcmp(name, "pagedown") == 0) {
        key_code = 121;
    } else {
        return;
    }
    event = [NSEvent keyEventWithType:NSEventTypeKeyDown
                             location:NSMakePoint(0, 0)
                        modifierFlags:0
                            timestamp:[[NSProcessInfo processInfo] systemUptime]
                           windowNumber:g_window.windowNumber
                              context:nil
                           characters:characters
          charactersIgnoringModifiers:characters
                          isARepeat:NO
                            keyCode:key_code];
    [g_app postEvent:event atStart:NO];
}

static void nui_test_init(void) {
    const char *path = getenv("NAXUI_MACOS_CONTROL_FILE");
    if (!path || !path[0]) return;
    g_control = fopen(path, "r");
    if (!g_control) {
        fprintf(stderr, "[NaxUI] macOS control file unavailable: %s\n", path);
        return;
    }
    printf("[NaxUI] macOS test control file=%s\n", path);
    fflush(stdout);
}

static void nui_test_pump(void) {
    char line[2048];
    if (!g_control) return;
    for (;;) {
        char *newline;
        clearerr(g_control);
        if (!fgets(line, sizeof(line), g_control)) break;
        newline = strpbrk(line, "\r\n");
        if (newline) *newline = 0;
        if (!line[0]) continue;
        printf("SMOKE control=%s\n", line);
        fflush(stdout);
        if (strcmp(line, "state") == 0) {
            nui_test_emit_state("state");
        } else if (strncmp(line, "state ", 6) == 0) {
            nui_test_emit_state(line + 6);
        } else if (strcmp(line, "a11y") == 0) {
            printf("SMOKE a11y=%s\n", g_a11y_json);
            fflush(stdout);
        } else if (strncmp(line, "a11y ", 5) == 0) {
            printf("SMOKE a11y label=%s json=%s\n", line + 5, g_a11y_json);
            fflush(stdout);
        } else if (strcmp(line, "a11y-native") == 0) {
            nui_test_emit_native_a11y("state");
        } else if (strncmp(line, "a11y-native ", 12) == 0) {
            nui_test_emit_native_a11y(line + 12);
        } else if (strcmp(line, "ime-state") == 0) {
            nui_test_emit_ime_state("query", nil);
        } else if (strncmp(line, "ime-mark ", 9) == 0) {
            NSString *text = [NSString stringWithUTF8String:line + 9];
            if (g_view && text) {
                [g_view setMarkedText:text
                       selectedRange:NSMakeRange(text.length, 0)
                  replacementRange:NSMakeRange(NSNotFound, 0)];
                printf("SMOKE action=ime-mark utf16-len=%lu\n",
                       (unsigned long) text.length);
                fflush(stdout);
            }
        } else if (strncmp(line, "ime-select ", 11) == 0) {
            int selected = atoi(line + 11);
            NSString *text = g_preedit_text[0]
                                 ? [NSString stringWithUTF8String:g_preedit_text]
                                 : nil;
            if (g_view && text) {
                if (selected < 0) selected = 0;
                if ((NSUInteger) selected > text.length)
                    selected = (int) text.length;
                [g_view setMarkedText:text
                       selectedRange:NSMakeRange((NSUInteger) selected, 0)
                  replacementRange:NSMakeRange(NSNotFound, 0)];
                printf("SMOKE action=ime-select caret-utf16=%d\n", selected);
                fflush(stdout);
            }
        } else if (strncmp(line, "ime-commit ", 11) == 0) {
            NSString *text = [NSString stringWithUTF8String:line + 11];
            if (g_view && text) {
                [g_view insertText:text
                  replacementRange:NSMakeRange(NSNotFound, 0)];
                printf("SMOKE action=ime-commit utf16-len=%lu\n",
                       (unsigned long) text.length);
                fflush(stdout);
            }
        } else if (strcmp(line, "ime-cancel") == 0) {
            if (g_view) {
                [g_view unmarkText];
                printf("SMOKE action=ime-cancel\n");
                fflush(stdout);
            }
        } else if (strncmp(line, "click ", 6) == 0) {
            int x = 0;
            int y = 0;
            if (sscanf(line + 6, "%d %d", &x, &y) == 2) {
                nui_test_post_mouse_click(x, y);
                printf("SMOKE action=click x=%d y=%d\n", x, y);
                fflush(stdout);
            }
        } else if (strncmp(line, "scroll ", 7) == 0) {
            int x = 0;
            int y = 0;
            int amount = 0;
            if (sscanf(line + 7, "%d %d %d", &x, &y, &amount) == 3) {
                nui_event_push_scroll(x, y, amount);
                printf("SMOKE action=scroll x=%d y=%d amount=%d\n",
                       x, y, amount);
                fflush(stdout);
            }
        } else if (strncmp(line, "type ", 5) == 0) {
            nui_test_post_text(line + 5);
            printf("SMOKE action=type text=%s\n", line + 5);
            fflush(stdout);
        } else if (strncmp(line, "type-exact ", 11) == 0) {
            nui_test_post_exact_text(line + 11);
            printf("SMOKE action=type-exact text=%s\n", line + 11);
            fflush(stdout);
        } else if (strncmp(line, "key ", 4) == 0) {
            nui_test_post_named_key(line + 4);
            printf("SMOKE action=key name=%s\n", line + 4);
            fflush(stdout);
        } else if (strncmp(line, "resize ", 7) == 0) {
            int width = 0;
            int height = 0;
            if (sscanf(line + 7, "%d %d", &width, &height) == 2 &&
                g_window) {
                [g_window setContentSize:NSMakeSize(width, height)];
                printf("SMOKE action=resize requested=%dx%d actual=%dx%d\n",
                       width, height, nui_content_width(),
                       nui_content_height());
                fflush(stdout);
            }
        } else if (strcmp(line, "close") == 0) {
            if (g_window) {
                [g_window performClose:nil];
                printf("SMOKE action=close requested\n");
                fflush(stdout);
            }
        } else {
            printf("SMOKE action=unknown command=%s\n", line);
            fflush(stdout);
        }
    }
}
#else
static void nui_test_init(void) {}
static void nui_test_pump(void) {}
#endif
