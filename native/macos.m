// Native macOS backend for NaxUI.
//
// This is a real Cocoa backend, not a descriptor.  It owns an NSWindow and an
// NSView event lifecycle, paints into a CoreGraphics bitmap, and presents that
// bitmap through the same nu_* primitive boundary used by the other native
// backends.  The shared Nax node tree still comes from core/paint.n; this file
// only implements primitives, events, and platform services.
//
// Rendering uses CoreGraphics plus CoreText.  Retina displays render at the
// view's backing scale while layout and text metrics stay in points.  No Metal
// path is assumed here; a real window and screenshot are the acceptance bar.

#import <AppKit/AppKit.h>
#import <CoreText/CoreText.h>
#import <ImageIO/ImageIO.h>

#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define NU_EVENT_MAX_TEXT 1024
#define NU_EVENT_QUEUE 64
#define NU_CLIP_MAX 32
#define NU_FONT_CACHE 64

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

static char g_a11y_json[8192];
static int g_preedit_active;
static char g_preedit_text[512];
static int g_preedit_caret;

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
static void nui_handle_key_event(NSEvent *event);
static void nui_refresh_backing_scale(void);
static void nui_test_init(void);
static void nui_test_pump(void);
void nu_close(void);

@interface NaxUIView : NSView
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

#ifdef NAXUI_MACOS_TEST_CONTROL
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

static int nui_write_png(CGContextRef ctx, const char *path) {
    CGImageRef image;
    CFURLRef url;
    CGImageDestinationRef destination;
    int ok;
    if (!ctx || !path || !path[0]) return 0;
    image = CGBitmapContextCreateImage(ctx);
    if (!image) return 0;
    url = CFURLCreateFromFileSystemRepresentation(
        kCFAllocatorDefault, (const UInt8 *) path, (CFIndex) strlen(path),
        false);
    if (!url) {
        CGImageRelease(image);
        return 0;
    }
    destination = CGImageDestinationCreateWithURL(url, CFSTR("public.png"), 1,
                                                   NULL);
    CFRelease(url);
    if (!destination) {
        CGImageRelease(image);
        return 0;
    }
    CGImageDestinationAddImage(destination, image, NULL);
    ok = CGImageDestinationFinalize(destination) ? 1 : 0;
    CFRelease(destination);
    CGImageRelease(image);
    return ok;
}

static void nui_publish_frame(void) {
    CGImageRef image;
    NSImage *ns_image;
    NSDictionary *hints;
    if (!g_view || !g_back.ctx) return;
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
}

@implementation NaxUIView

- (BOOL)isFlipped {
    return YES;
}

- (BOOL)acceptsFirstResponder {
    return YES;
}

- (BOOL)becomeFirstResponder {
    return YES;
}

- (void)drawRect:(NSRect)dirty_rect {
    (void) dirty_rect;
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
    nui_handle_key_event(event);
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
        default:
            break;
    }

    characters = event.characters;
    if (characters.length == 0) return;
    if (command || control) return;
    const char *utf8 = characters.UTF8String;
    if (!utf8 || !utf8[0]) return;
#ifdef NAXUI_MACOS_TEST_CONTROL
    fprintf(stderr, "SMOKE key-down chars=%s length=%lu\n", utf8,
            (unsigned long) characters.length);
    fflush(stderr);
#endif
    nui_event_push_text(utf8);
}

int nu_open(int width, int height, const char *title) {
    NSString *window_title;
    NSRect content_rect;
    NSWindowStyleMask style;
    nu_surface_t *surface;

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
    g_snapshot = 0;
    nui_clip_reset();
    g_window_open = 1;
    [g_window makeKeyAndOrderFront:nil];
    [g_app activateIgnoringOtherApps:YES];
    [g_window makeFirstResponder:g_view];

    printf("[NaxUI] macOS Cocoa + CoreGraphics window backend\n");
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
    if (!json) return;
    snprintf(g_a11y_json, sizeof(g_a11y_json), "%s", json);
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
void nu_set_spot(int x, int y) { (void) x; (void) y; }
void nu_preedit_draw(int x, int y, int size, int caret_x, int text_w) {
    (void) x;
    (void) y;
    (void) size;
    (void) caret_x;
    (void) text_w;
}

void nu_close(void) {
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
    printf("SMOKE state label=%s content=%dx%d pixels=%dx%d scale=%d "
           "framebuffer=%016llx colors=%d\n",
           label ? label : "state", nui_content_width(), nui_content_height(),
           g_back.ctx ? (int) CGBitmapContextGetWidth(g_back.ctx) : 0,
           g_back.ctx ? (int) CGBitmapContextGetHeight(g_back.ctx) : 0,
           g_pixel_scale, nui_framebuffer_hash(), nui_framebuffer_colors());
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
        } else if (strncmp(line, "click ", 6) == 0) {
            int x = 0;
            int y = 0;
            if (sscanf(line + 6, "%d %d", &x, &y) == 2) {
                nui_test_post_mouse_click(x, y);
                printf("SMOKE action=click x=%d y=%d\n", x, y);
                fflush(stdout);
            }
        } else if (strncmp(line, "type ", 5) == 0) {
            nui_test_post_text(line + 5);
            printf("SMOKE action=type text=%s\n", line + 5);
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
