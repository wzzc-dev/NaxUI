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
// On the Metal path, CoreText rasterizes ordinary glyphs once into a shared R8
// atlas and Metal draws text as textured quads.  Color glyph runs (Apple Color
// Emoji) cannot be stored in that alpha-only atlas, so they are rasterized into
// separate premultiplied RGBA textures and drawn by a dedicated color pipeline.
// CoreGraphics still owns non-text primitives and remains the full software
// fallback.  Retina displays render at the view's backing scale while layout
// and text metrics stay in points.  The Metal path is a real GPU present path,
// not a claim based on compile-time availability: it is marked active only
// after a drawable frame has been submitted successfully.

#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>
#import <CoreText/CoreText.h>
#import <ImageIO/ImageIO.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <ServiceManagement/ServiceManagement.h>
#import <UserNotifications/UserNotifications.h>

#include <errno.h>
#include <fcntl.h>
#include <mach-o/dyld.h>
#include <math.h>
#include <poll.h>
#include <signal.h>
#include <dispatch/dispatch.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/file.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <unistd.h>

#include "glyph_atlas.h"
#include "platform.h"

#define NU_EVENT_MAX_TEXT 1024
#define NU_EVENT_QUEUE 64
#define NU_CLIP_MAX 32
#define NU_BACKGROUND_RECT_MAX 2048
#define NU_FONT_CACHE 128
#define NU_LINE_CACHE 2048
#define NU_SHORT_LINE_CACHE 1024
#define NU_TYPESETTER_CACHE 256
#define NU_WRAP_WIDTH_CACHE 16384
#define NU_TEXT_CACHE_WAYS 4
#define NU_WRAPS_PER_TEXT 8
#define NU_WRAP_MAX_LINES 64
#define NU_EVENT_REDRAW 8
#define NU_TEXT_COMMAND_MAX 4096
#define NU_TEXT_BYTES_MAX 4096
#define NU_GLYPH_QUAD_MAX 32768
#define NU_GLYPH_BATCH_MAX 512
#define NU_COLOR_GLYPH_CACHE 256
#define NU_COLOR_QUAD_MAX 512
#define NU_COLOR_BATCH_MAX 512
#define NU_ATLAS_INITIAL_SIZE 1024
#define NU_ATLAS_MAX_SIZE 4096
#define NU_DESKTOP_PATH_MAX 4096
#define NU_DESKTOP_MENU_DEPTH_MAX 12
#define NU_DESKTOP_HOTKEY_MAX 16
#define NU_DEEP_LINK_MAX 8
#define NU_DEEP_LINK_URL_MAX 2048
#define NU_RECENT_DOCUMENTS_MAX 12
#define NU_RECENT_DOCUMENTS_BUFFER 16384
#define NU_OPEN_FILE_MAX 8
#define NU_HANDOFF_MESSAGE_MAX 8192
#define NU_HANDOFF_ACK_MAX 512
#define NU_SINGLE_INSTANCE_PATH_MAX 192
#define NU_SINGLE_INSTANCE_CONNECT_MS 500
#define NU_SINGLE_INSTANCE_ACK_MS 1500
#define NU_RELAUNCH_WAIT_MS 10000
#define NU_RELAUNCH_ARG_MAX 64
#define NU_MAX_WINDOWS 16

typedef struct {
    int x;
    int y;
    int size;
    int bold;
    int italic;
    int rgb;
    int alpha;
    int clip_x;
    int clip_y;
    int clip_w;
    int clip_h;
    CTLineRef line;
    CGFloat ascent;
} nu_text_command_t;

typedef struct {
    float x;
    float y;
    float u;
    float v;
    float r;
    float g;
    float b;
    float a;
} nu_glyph_vertex_t;

typedef struct {
    int start;
    int count;
    int clip_x;
    int clip_y;
    int clip_w;
    int clip_h;
} nu_glyph_batch_t;

typedef struct {
    CTFontRef font;
    CGGlyph glyph;
} nu_glyph_request_t;

typedef struct {
    CTFontRef font;
    CGGlyph glyph;
} nu_color_glyph_request_t;

typedef struct {
    uint64_t key;
    int width;
    int height;
    float quad_x;
    float quad_y;
    int texture_slot;
    int used;
} nu_color_glyph_t;

typedef struct {
    int start;
    int count;
    int clip_x;
    int clip_y;
    int clip_w;
    int clip_h;
    int texture_slot;
} nu_color_batch_t;

typedef struct {
    int code;
    int window_id;
    int x;
    int y;
    int key;
    int scroll;
    int scroll_x;
    int width;
    int height;
    int shift;
    int ctrl;
    int alt;
    int meta;
    int repeat;
    char text[NU_EVENT_MAX_TEXT];
} nu_event_t;

typedef struct {
    CGRect rect;
    CGRect clip;
    int rgb;
    int alpha;
    int radius;
} nu_background_rect_t;

typedef struct {
    nu_background_rect_t *rects;
    int count;
    int capacity;
    int color;
    uint64_t signature;
} nu_background_t;

typedef struct {
    CGContextRef ctx;
    int logical_width;
    int logical_height;
    int scale;
    nu_background_t background;
    nu_background_t rasterized_background;
    BOOL background_pending;
    BOOL background_signature_valid;
    BOOL rasterized_background_valid;
} nu_surface_t;

@class NaxUIView;
@class NaxUIDelegate;

@interface NaxUIWindowContext : NSObject {
@public
    nu_surface_t back;
    int pixel_scale;
    unsigned long long frame_text_signature;
    int present_frames;
    int metal_frames;
    int present_backend;
    char present_reason[256];
    char *a11y_json;
    size_t a11y_json_capacity;
    int preedit_active;
    char preedit_text[512];
    int preedit_caret;
    int preedit_caret_utf16;
    int preedit_utf16_len;
    int spot_x;
    int spot_y;
    int spot_set;
    _Atomic int pending_mode;
    char title[512];
}
@property(nonatomic, assign) int windowId;
@property(nonatomic, assign) BOOL used;
@property(nonatomic, strong) NSWindow *window;
@property(nonatomic, strong) NaxUIView *view;
@property(nonatomic, strong) NaxUIDelegate *delegate;
@property(nonatomic, strong) CAMetalLayer *metalLayer;
@property(nonatomic, strong) id<MTLTexture> metalTexture;
@property(nonatomic, assign) int metalTextureWidth;
@property(nonatomic, assign) int metalTextureHeight;
@property(nonatomic, assign) unsigned long long metalBackgroundHash;
@property(nonatomic, assign) BOOL metalBackgroundHashValid;
@property(nonatomic, assign) BOOL metalBackgroundUsesCommands;
@property(nonatomic, strong) NSArray *a11yChildren;
@property(nonatomic, strong) NSString *a11yRootLabel;
@property(nonatomic, strong) NSString *a11yRootHint;
@property(nonatomic, strong) NSArray *a11yLiveNodes;
@property(nonatomic, assign) NSUInteger a11yLayoutHash;
@property(nonatomic, strong) NSAccessibilityElement *a11yFocusedElement;
@property(nonatomic, strong) NSString *a11yFocusPath;
@property(nonatomic, assign) BOOL a11yFocusEditable;
@end

@interface NaxA11yElement : NSAccessibilityElement
@property(nonatomic, assign) BOOL naxExpandedRelevant;
@property(nonatomic, assign) BOOL naxLiveRegion;
@property(nonatomic, assign) BOOL naxSelectedRelevant;
@property(nonatomic, assign) BOOL naxValueRelevant;
@property(nonatomic, assign) BOOL naxRangeRelevant;
@property(nonatomic, assign) BOOL naxPlaceholderRelevant;
@property(nonatomic, assign) BOOL naxSelectionRelevant;
@property(nonatomic, assign) BOOL naxFocused;
@end

@implementation NaxA11yElement
- (BOOL)isAccessibilityFocused {
    return self.naxFocused;
}

- (void)setAccessibilityFocused:(BOOL)focused {
    self.naxFocused = focused;
}

- (BOOL)respondsToSelector:(SEL)selector {
    if (selector == @selector(isAccessibilityExpanded)) {
        return self.naxExpandedRelevant;
    }
    if (selector == @selector(isAccessibilitySelected)) {
        return self.naxSelectedRelevant;
    }
    if (selector == @selector(accessibilityValue)) {
        return self.naxValueRelevant;
    }
    if (selector == @selector(accessibilityMinValue) ||
        selector == @selector(accessibilityMaxValue)) {
        return self.naxRangeRelevant;
    }
    if (selector == @selector(accessibilityPlaceholderValue)) {
        return self.naxPlaceholderRelevant;
    }
    if (selector == @selector(accessibilitySelectedTextRange)) {
        return self.naxSelectionRelevant;
    }
    return [super respondsToSelector:selector];
}
@end

static NaxUIWindowContext *g_windows[NU_MAX_WINDOWS];
static int g_active_window = -1;

static NaxUIWindowContext *nui_window_context(int id) {
    if (id < 0 || id >= NU_MAX_WINDOWS) id = 0;
    if (!g_windows[id]) g_windows[id] = [[NaxUIWindowContext alloc] init];
    return g_windows[id];
}

static NaxUIWindowContext *nui_active_context(void) {
    return nui_window_context(g_active_window >= 0 ? g_active_window : 0);
}

#define g_back (nui_active_context()->back)
#define g_pixel_scale (nui_active_context()->pixel_scale)
#define g_frame_text_signature (nui_active_context()->frame_text_signature)
#define g_present_frames (nui_active_context()->present_frames)
#define g_metal_frames (nui_active_context()->metal_frames)
#define g_present_backend (nui_active_context()->present_backend)
#define g_present_reason (nui_active_context()->present_reason)
#define g_view (nui_active_context().view)
#define g_window (nui_active_context().window)
#define g_mtl_layer (nui_active_context().metalLayer)
#define g_mtl_texture (nui_active_context().metalTexture)
#define g_mtl_texture_width (nui_active_context().metalTextureWidth)
#define g_mtl_texture_height (nui_active_context().metalTextureHeight)
#define g_mtl_background_hash (nui_active_context().metalBackgroundHash)
#define g_mtl_background_hash_valid (nui_active_context().metalBackgroundHashValid)
#define g_a11y_json (nui_active_context()->a11y_json)
#define g_a11y_children (nui_active_context().a11yChildren)
#define g_a11y_root_label (nui_active_context().a11yRootLabel)
#define g_a11y_root_hint (nui_active_context().a11yRootHint)
#define g_a11y_layout_hash (nui_active_context().a11yLayoutHash)
#define g_preedit_active (nui_active_context()->preedit_active)
#define g_preedit_text (nui_active_context()->preedit_text)
#define g_preedit_caret (nui_active_context()->preedit_caret)
#define g_preedit_caret_utf16 (nui_active_context()->preedit_caret_utf16)
#define g_preedit_utf16_len (nui_active_context()->preedit_utf16_len)
#define g_spot_x (nui_active_context()->spot_x)
#define g_spot_y (nui_active_context()->spot_y)
#define g_spot_set (nui_active_context()->spot_set)

static nu_event_t g_queue[NU_EVENT_QUEUE];
static int g_queue_head;
static int g_queue_tail;
static int g_queue_count;
static nu_event_t g_current;

static CGRect g_clip[NU_CLIP_MAX];
static CGPoint g_clip_quad[NU_CLIP_MAX][4];
static int g_clip_depth;
static CGAffineTransform g_local_transform;
static CGAffineTransform g_local_inverse;
static CGAffineTransform g_local_stack[NU_CLIP_MAX];
static int g_transform_depth;

static nu_surface_t g_snap;
static int g_snapshot;

static CTFontRef g_fonts[NU_FONT_CACHE];
static int g_font_sizes[NU_FONT_CACHE];
static int g_font_bolds[NU_FONT_CACHE];
static int g_font_italics[NU_FONT_CACHE];
static int g_font_count;

// Cap box per font, keyed by size and weight. Core centres control labels on
// the cap box, so the two numbers are asked for on every text draw; cache them
// the same way the fonts are cached.
#define NU_CAP_CACHE 64
static int g_cap_keys[NU_CAP_CACHE];
static int g_cap_heights[NU_CAP_CACHE];
static int g_cap_offsets[NU_CAP_CACHE];
static int g_cap_count;

typedef struct {
    uint64_t hash;
    int size;
    int bold;
    int italic;
    int rgb;
    int alpha;
    char *text;
    CTLineRef line;
    CGFloat ascent;
} nu_line_cache_t;

typedef struct {
    int width;
    int count;
    int ends[NU_WRAP_MAX_LINES];
} nu_wrap_t;

typedef struct {
    char *text;
    uint64_t hash;
    uint64_t id;
    int size;
    int bold;
    int next_wrap;
    CTTypesetterRef typesetter;
    nu_wrap_t wraps[NU_WRAPS_PER_TEXT];
} nu_typesetter_cache_t;

typedef struct {
    uint64_t text_id;
    int start;
    int end;
    double width;
} nu_wrap_width_t;

static nu_line_cache_t g_lines[NU_LINE_CACHE];
// Lines that carry an explicit foreground color. CoreText ignores the
// CGContext fill color when the attributed string has no foreground color
// attribute and falls back to black, so drawing paths keep their own cache.
static nu_line_cache_t g_color_lines[NU_LINE_CACHE];
static nu_typesetter_cache_t g_typesetters[NU_TYPESETTER_CACHE];
static nu_wrap_width_t g_wrap_widths[NU_WRAP_WIDTH_CACHE];
static uint8_t g_wrap_width_next[NU_WRAP_WIDTH_CACHE / NU_TEXT_CACHE_WAYS];
static uint64_t g_next_typesetter_id;
static int g_single_wrap_end;

static uint64_t g_glyph_ink_keys[2048];
static BOOL g_glyph_ink_values[2048];

static nu_text_command_t g_text_commands[NU_TEXT_COMMAND_MAX];
static int g_text_command_count;
static int g_text_frame_software;
#ifdef NAXUI_MACOS_TEST_CONTROL
static uint64_t g_queued_text_signature;
#endif
static nu_glyph_atlas_t *g_glyph_atlas;
static nu_glyph_vertex_t g_glyph_vertices[NU_GLYPH_QUAD_MAX * 6];
static nu_glyph_batch_t g_glyph_batches[NU_GLYPH_BATCH_MAX];
static int g_glyph_vertex_count;
static int g_glyph_batch_count;
static int g_glyph_quad_count;
static nu_color_glyph_t g_color_glyphs[NU_COLOR_GLYPH_CACHE];
static int g_color_glyph_count;
static nu_glyph_vertex_t g_color_vertices[NU_COLOR_QUAD_MAX * 6];
static nu_color_batch_t g_color_batches[NU_COLOR_BATCH_MAX];
static int g_color_vertex_count;
static int g_color_batch_count;
static int g_color_quad_count;
static NSMutableArray<id<MTLTexture>> *g_color_textures;
static unsigned long long g_atlas_upload_bytes;
static unsigned long long g_atlas_upload_count;

#define NU_IMAGE_CACHE 8
#define NU_IMAGE_PATH 512
static CGImageRef g_images[NU_IMAGE_CACHE];
static char g_image_paths[NU_IMAGE_CACHE][NU_IMAGE_PATH];
static int g_image_count;
static int g_image_next;

static int g_key_input_handled;
static int g_key_tokens[NU_MAX_WINDOWS][256];
static unsigned short g_active_key_code;
static NSEvent *g_active_key_event;

typedef enum {
    NU_PRESENT_UNKNOWN = 0,
    NU_PRESENT_METAL,
    NU_PRESENT_COREGRAPHICS
} nu_present_kind_t;

static id<MTLDevice> g_mtl_device;
static id<MTLCommandQueue> g_mtl_queue;
static id<MTLLibrary> g_mtl_library;
static id<MTLRenderPipelineState> g_mtl_pipeline;
static id<MTLRenderPipelineState> g_mtl_glyph_pipeline;
static id<MTLRenderPipelineState> g_mtl_color_pipeline;
static id<MTLTexture> g_mtl_atlas_texture;
static id<MTLBuffer> g_mtl_glyph_buffer;
static id<MTLBuffer> g_mtl_color_buffer;
static int g_mtl_atlas_texture_width;
static int g_mtl_atlas_texture_height;
static int g_mtl_ready;
static int g_mtl_failed;
static char g_mtl_reason[256];
static char g_mtl_device_name[128];


@class NaxUIView;
@class NaxUIDelegate;

static NSApplication *g_app;
static NaxUIDelegate *g_delegate;
static id g_command_shortcut_monitor;

static NSMenu *g_context_menu;
static NSMenu *g_dock_menu;
static char g_desktop_last_path[NU_DESKTOP_PATH_MAX];
static int g_desktop_message_result = -1;
static int g_notification_auth_checked;
static int g_notification_authorized;
static char g_notification_blocker[512];
static int g_hotkey_handler_installed;
static EventHandlerRef g_hotkey_handler_ref;
static NSStatusItem *g_tray_status_item;
static NSMenu *g_tray_menu;
static NSMutableArray<NSString *> *g_deep_link_queue;
static int g_deep_link_first_view_taken;
static int g_launch_events_pumped;
static char g_deep_link_take_buffer[NU_DEEP_LINK_URL_MAX];
static char g_deep_link_blocker[512];
static char g_recent_documents_blocker[512];
static char g_recent_documents_buffer[NU_RECENT_DOCUMENTS_BUFFER];
static char g_start_at_login_blocker[2048];
static int g_open_file_pending_error;
static char g_open_file_error[512];
static char g_open_files[NU_OPEN_FILE_MAX][NU_DESKTOP_PATH_MAX];
static int g_open_file_head;
static int g_open_file_tail;
static int g_open_file_count;
static char g_open_file_take_buffer[NU_DESKTOP_PATH_MAX];
static int g_activate_pending;
static char g_activate_take_buffer[256];
static int g_quit_guard_armed;
static int g_quit_allowed;
static int g_quit_pending;
static int g_single_instance_role;
static char g_single_instance_identity[256];
static char g_single_instance_state[1024];
static char g_single_instance_error[512];
static char g_single_instance_socket_path[NU_SINGLE_INSTANCE_PATH_MAX];
static char g_single_instance_lock_path[NU_SINGLE_INSTANCE_PATH_MAX];
static int g_single_instance_lock_fd = -1;
static int g_single_instance_listen_fd = -1;
static int g_single_instance_started;
static int g_launch_args_captured;
static char g_relaunch_blocker[512];

typedef struct {
    EventHotKeyRef ref;
    int token;
    int used;
} nu_hotkey_t;

static nu_hotkey_t g_hotkeys[NU_DESKTOP_HOTKEY_MAX];

#ifdef NAXUI_MACOS_TEST_CONTROL
static FILE *g_control;
static unsigned long g_test_event_number = 1;
static int g_test_alert_button = -1;
static int g_test_open_override;
static int g_test_save_override;
static char g_test_open_path[NU_DESKTOP_PATH_MAX];
static char g_test_save_path[NU_DESKTOP_PATH_MAX];
static int g_test_reduce_motion = -1;
#endif

static void nui_event_push(const nu_event_t *event);
static void nui_event_push_click(int window_id, int x, int y, int shift, int ctrl,
                                 int alt, int meta);
static void nui_event_push_drag(int window_id, int x, int y, int shift, int ctrl,
                                int alt, int meta);
static void nui_event_push_drag_end(int window_id);
static void nui_event_push_key(int window_id, int key, int shift, int ctrl, int alt);
static void nui_event_push_key_ex(int window_id, int code, int key, int shift,
                                  int ctrl, int alt, int meta, int repeat);
static void nui_event_push_text(int window_id, const char *text);
static void nui_event_push_resize(int window_id, int width, int height);
static void nui_event_push_close(int window_id);
static void nui_event_push_scroll(int window_id, int x, int y, int amount,
                                 int amount_x);
static void nui_event_push_paste(int window_id, const char *text);
static void nui_event_push_redraw(int window_id);
static void nui_event_push_desktop(int window_id, int token, int kind);
static void nui_event_push_quit(void);
static void nui_event_push_lifecycle(int code, int window_id);
static void nui_pump_events(void);
static void nui_event_push_pointer_move(int window_id, int x, int y);
static void nui_event_push_pointer_leave(int window_id);
static void nui_event_push_pointer_blur(int window_id);
static void nui_handle_key_event(NSEvent *event, int window_id);
static void nui_handle_key_up_event(NSEvent *event, int window_id);
static void nui_refresh_backing_scale(NSWindow *window);
static void nui_set_preedit(NSString *text, NSRange selected_range);
static void nui_clear_preedit(void);
static void nui_metal_shutdown(void);
static int nui_metal_init(void);
static int nui_metal_present(void);
static int nui_atlas_init(void);
static void nui_atlas_shutdown(void);
static int nui_build_glyph_quads(void);
static int nui_metal_draw_glyph_quads(id<MTLRenderCommandEncoder> encoder,
                                      size_t width, size_t height);
static void nui_flush_text_commands_software(void);
static void nui_clear_text_commands(void);
static BOOL nui_a11y_rebuild(BOOL *layout_changed);
static BOOL nui_a11y_should_announce_value_change(id element);
static void nui_a11y_announce_new_live_nodes(NSArray *previous,
                                             NSArray *current);
static int nui_desktop_show_context_menu(NSPoint point);
#ifdef NAXUI_MACOS_TEST_CONTROL
static void nui_test_log_key_down(NSEvent *event);
static void nui_test_emit_ime_state(const char *event, NSString *committed);
static void nui_test_emit_native_a11y(const char *label);
static int nui_content_height(void);
#endif
static void nui_test_init(void);
static void nui_test_pump(void);
static int nui_deep_link_accept(NSURL *url, int running);
static void nui_prepare_app(void);
static int nui_open_file_accept(NSString *path, int running);
static int nui_open_url_accept(NSURL *url, int running);
static int nui_activate_request(int running);
static int nui_single_instance_pump(void);
static int nui_sm_main_service_status(void);
static int nui_launch_agent_loaded(void);
static NSString *nui_launch_agent_path(void);
void nu_close(void);
int nu_preedit_active(void);
const char *nu_preedit_text(void);
int nu_preedit_caret(void);

@interface NaxUIView : NSView <NSTextInputClient>
@property(nonatomic, strong) NSImage *nuiImage;
@property(nonatomic, strong) NSTrackingArea *nuiTrackingArea;
@end

@implementation NaxUIWindowContext
@end

@interface NaxUIWindow : NSWindow
@end

@implementation NaxUIWindow

// Borderless NSWindows report canBecomeKeyWindow=NO, which keeps real HID
// keyboard input out of a borderless NaxUI window. NaxUI owns its responder
// chain, so both key and main status are valid for every style mask.
- (BOOL)canBecomeKeyWindow {
    return YES;
}

- (BOOL)canBecomeMainWindow {
    return YES;
}

@end

static int nui_window_id_for_window(NSWindow *window) {
    if (!window) return -1;
    for (int i = 0; i < NU_MAX_WINDOWS; i++) {
        NaxUIWindowContext *ctx = g_windows[i];
        if (ctx && ctx.used && ctx.window == window) return i;
    }
    return -1;
}

static int nui_window_id_for_view(NaxUIView *view) {
    if (!view) return -1;
    for (int i = 0; i < NU_MAX_WINDOWS; i++) {
        NaxUIWindowContext *ctx = g_windows[i];
        if (ctx && ctx.used && ctx.view == view) return i;
    }
    return -1;
}

static int nui_active_window_id(void) {
    NaxUIWindowContext *ctx;
    if (g_active_window < 0) return -1;
    ctx = g_windows[g_active_window];
    return ctx && ctx.used ? g_active_window : -1;
}

static int nui_focused_window_id(void) {
    int id = nui_window_id_for_window([NSApp keyWindow]);
    if (id >= 0) return id;
    if (g_active_window >= 0) {
        NaxUIWindowContext *ctx = g_windows[g_active_window];
        if (ctx && ctx.used) return g_active_window;
    }
    for (int i = 0; i < NU_MAX_WINDOWS; i++) {
        NaxUIWindowContext *ctx = g_windows[i];
        if (ctx && ctx.used) return i;
    }
    return -1;
}

static nu_surface_t *nui_active_surface(void) {
    return g_snapshot ? &g_snap : &g_back;
}

static void nui_surface_free(nu_surface_t *surface) {
    if (!surface) return;
    if (surface->ctx) CGContextRelease(surface->ctx);
    free(surface->background.rects);
    free(surface->rasterized_background.rects);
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

static void nui_transform_reset(void) {
    nu_surface_t *surface = nui_active_surface();
    if (surface && surface->ctx) {
        while (g_transform_depth > 0) {
            CGContextRestoreGState(surface->ctx);
            g_transform_depth--;
        }
    }
    g_transform_depth = 0;
    g_local_transform = CGAffineTransformIdentity;
    g_local_inverse = CGAffineTransformIdentity;
}

static void nui_clip_reset(void) {
    g_clip_depth = 0;
    nui_transform_reset();
}

static void nui_add_world_clip_path(CGContextRef ctx, CGPoint quad[4]) {
    CGMutablePathRef path = CGPathCreateMutable();
    int i;
    if (!path) return;
    for (i = 0; i < 4; i++) {
        CGPoint point = CGPointApplyAffineTransform(quad[i], g_local_inverse);
        if (i == 0) {
            CGPathMoveToPoint(path, NULL, point.x, point.y);
        } else {
            CGPathAddLineToPoint(path, NULL, point.x, point.y);
        }
    }
    CGPathCloseSubpath(path);
    CGContextAddPath(ctx, path);
    CGPathRelease(path);
}

/* True when no local transform is active, so a clip rectangle is exact and the
   transformed clip path would describe the same region. */
static int nui_local_clip_is_identity(void) {
    CGAffineTransform t = g_local_transform;
    return fabs(t.a - 1.0) < 1e-6 && fabs(t.b) < 1e-6 &&
           fabs(t.c) < 1e-6 && fabs(t.d - 1.0) < 1e-6 &&
           fabs(t.tx) < 1e-6 && fabs(t.ty) < 1e-6;
}

static void nui_clip_for_text(CGContextRef ctx, nu_surface_t *surface, CGRect clip) {
    int i;
    if (surface == nui_active_surface() && g_clip_depth > 0 &&
        !nui_local_clip_is_identity()) {
        CGContextBeginPath(ctx);
        for (i = 0; i < g_clip_depth; i++)
            nui_add_world_clip_path(ctx, g_clip_quad[i]);
        CGContextClip(ctx);
        return;
    }
    CGContextClipToRect(ctx, clip);
}

static void nui_clip_begin(CGContextRef ctx) {
    int i;
    CGContextSaveGState(ctx);
    if (g_clip_depth > 0 && !nui_local_clip_is_identity()) {
        CGContextBeginPath(ctx);
        for (i = 0; i < g_clip_depth; i++) {
            nui_add_world_clip_path(ctx, g_clip_quad[i]);
        }
        CGContextClip(ctx);
    } else if (g_clip_depth > 0) {
        CGContextClipToRect(ctx, nui_current_clip());
    } else {
        CGContextClipToRect(ctx, nui_full_clip(nui_active_surface()));
    }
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

static void nui_fill_background(nu_surface_t *surface, int rgb) {
    CGContextSaveGState(surface->ctx);
    CGContextSetBlendMode(surface->ctx, kCGBlendModeCopy);
    nui_set_fill(surface->ctx, rgb, 255);
    CGContextFillRect(surface->ctx, nui_full_clip(surface));
    CGContextRestoreGState(surface->ctx);
}

static void nui_draw_background_rect(CGContextRef ctx, nu_background_rect_t rect) {
    CGContextSaveGState(ctx);
    CGContextClipToRect(ctx, rect.clip);
    nui_set_fill(ctx, rect.rgb, rect.alpha);
    if (rect.radius <= 0) {
        CGContextFillRect(ctx, rect.rect);
    } else {
        CGPathRef path = CGPathCreateWithRoundedRect(rect.rect, rect.radius,
                                                     rect.radius, NULL);
        if (path) {
            CGContextAddPath(ctx, path);
            CGContextFillPath(ctx);
            CGPathRelease(path);
        }
    }
    CGContextRestoreGState(ctx);
}

static void nui_rasterize_background(nu_surface_t *surface) {
    if (!surface->background_pending) return;
    // Reuse the same bitmap and Metal texture when a frame only changes text.
    if (!surface->rasterized_background_valid ||
        surface->rasterized_background.signature != surface->background.signature) {
        nui_fill_background(surface, surface->background.color);
        for (int i = 0; i < surface->background.count; i++)
            nui_draw_background_rect(surface->ctx, surface->background.rects[i]);
        nu_background_t previous = surface->rasterized_background;
        surface->rasterized_background = surface->background;
        surface->background = previous;
        surface->rasterized_background_valid = YES;
    }
    surface->background.count = 0;
    surface->background_pending = NO;
}

static void nui_begin_raster_draw(nu_surface_t *surface) {
    nui_rasterize_background(surface);
    surface->background_signature_valid = NO;
    surface->rasterized_background_valid = NO;
}

// Weight is the CSS integer scale: 400 regular, 500 medium, 700 bold. The
// symbolic traits only know regular and bold, so the intermediate weights are
// applied as a weight trait value; 700 keeps using the emphasized UI font so
// bold text keeps the metrics it always had.
static CGFloat nui_weight_trait(int weight) {
    if (weight <= 400) return 0.0;
    if (weight < 500) return 0.10;
    if (weight < 600) return 0.23;
    if (weight < 700) return 0.30;
    return 0.40;
}

static CTFontRef nui_font_with_trait(CTFontRef font, CGFloat weight, int size) {
    CGFloat value = weight;
    CFNumberRef number;
    CFDictionaryRef traits;
    CFDictionaryRef attributes;
    CTFontDescriptorRef descriptor;
    CTFontRef weighted;
    const void *trait_keys[1];
    const void *trait_values[1];
    const void *attribute_keys[1];
    const void *attribute_values[1];
    number = CFNumberCreate(NULL, kCFNumberCGFloatType, &value);
    if (!number) return NULL;
    trait_keys[0] = kCTFontWeightTrait;
    trait_values[0] = number;
    traits = CFDictionaryCreate(NULL, trait_keys, trait_values, 1,
                               &kCFTypeDictionaryKeyCallBacks,
                               &kCFTypeDictionaryValueCallBacks);
    CFRelease(number);
    if (!traits) return NULL;
    attribute_keys[0] = kCTFontTraitsAttribute;
    attribute_values[0] = traits;
    attributes = CFDictionaryCreate(NULL, attribute_keys, attribute_values, 1,
                                    &kCFTypeDictionaryKeyCallBacks,
                                    &kCFTypeDictionaryValueCallBacks);
    CFRelease(traits);
    if (!attributes) return NULL;
    descriptor = CTFontDescriptorCreateWithAttributes(attributes);
    CFRelease(attributes);
    if (!descriptor) return NULL;
    weighted = CTFontCreateCopyWithAttributes(font, (CGFloat) size, NULL,
                                              descriptor);
    CFRelease(descriptor);
    return weighted;
}

static CTFontRef nui_font_for(int size, int weight, int italic) {
    int i;
    CTFontRef font;
    CTFontRef styled;
    CTFontSymbolicTraits traits;
    CGFloat trait;
    if (size < 1) size = 14;
    if (size > 256) size = 256;
    if (weight <= 0) weight = 400;
    italic = italic ? 1 : 0;
    for (i = 0; i < g_font_count; i++) {
        if (g_font_sizes[i] == size && g_font_bolds[i] == weight &&
            g_font_italics[i] == italic)
            return g_fonts[i];
    }
    if (g_font_count >= NU_FONT_CACHE) return NULL;
    font = CTFontCreateUIFontForLanguage(
        weight >= 700 ? kCTFontUIFontEmphasizedSystem : kCTFontUIFontSystem,
        (CGFloat) size, NULL);
    if (!font) font = CTFontCreateWithName(CFSTR("Helvetica"), (CGFloat) size,
                                           NULL);
    if (!font) return NULL;
    trait = nui_weight_trait(weight);
    if (trait > 0.0 && weight < 700) {
        styled = nui_font_with_trait(font, trait, size);
        if (styled) {
            CFRelease(font);
            font = styled;
        }
    }
    if (italic) {
        traits = kCTFontItalicTrait |
                 (weight >= 600 ? kCTFontBoldTrait : 0);
        styled = CTFontCreateCopyWithSymbolicTraits(font, (CGFloat) size, NULL,
                                                    traits, traits);
        if (styled) {
            CFRelease(font);
            font = styled;
        }
    }
    g_fonts[g_font_count] = font;
    g_font_sizes[g_font_count] = size;
    g_font_bolds[g_font_count] = weight;
    g_font_italics[g_font_count] = italic;
    g_font_count++;
    return font;
}

static CFAttributedStringRef nui_attributed_string(const char *text, size_t length,
                                                    CTFontRef font, int rgb,
                                                    int alpha) {
    CFStringRef string;
    CFAttributedStringRef attributed;
    CGColorRef color = NULL;
    const void *keys[2];
    const void *values[2];
    CFIndex count = 1;
    if (!font) return NULL;
    string = CFStringCreateWithBytes(NULL, (const UInt8 *)text, (CFIndex)length,
                                     kCFStringEncodingUTF8, false);
    if (!string) return NULL;
    keys[0] = kCTFontAttributeName;
    values[0] = font;
    if (alpha >= 0) {
        // CTLineDraw ignores the context fill color without this attribute and
        // draws black, so drawing lines bake rgb/alpha into the line itself.
        CGFloat components[4] = {
            ((rgb >> 16) & 0xff) / 255.0,
            ((rgb >> 8) & 0xff) / 255.0,
            (rgb & 0xff) / 255.0,
            alpha / 255.0,
        };
        CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
        if (space) {
            color = CGColorCreate(space, components);
            CGColorSpaceRelease(space);
        }
        if (color) {
            keys[1] = kCTForegroundColorAttributeName;
            values[1] = color;
            count = 2;
        }
    }
    CFDictionaryRef attributes = CFDictionaryCreate(
        NULL, keys, values, count, &kCFTypeDictionaryKeyCallBacks,
        &kCFTypeDictionaryValueCallBacks);
    attributed = attributes ? CFAttributedStringCreate(NULL, string, attributes) : NULL;
    if (attributes) CFRelease(attributes);
    if (color) CGColorRelease(color);
    CFRelease(string);
    return attributed;
}

static uint64_t nui_hash_mix(uint64_t hash, const void *bytes, size_t length) {
    const unsigned char *p = (const unsigned char *) bytes;
    size_t i;
    for (i = 0; i < length; i++) {
        hash ^= p[i];
        hash *= 1099511628211ULL;
    }
    return hash;
}

static CTLineRef nui_shape_line(const char *text, size_t length,
                               int size, int bold, int italic) {
    @autoreleasepool {
        CFAttributedStringRef attributed =
            nui_attributed_string(text, length, nui_font_for(size, bold, italic),
                                  0, -1);
        if (!attributed) return NULL;
        CTLineRef line = CTLineCreateWithAttributedString(attributed);
        CFRelease(attributed);
        return line;
    }
}

static CTLineRef nui_shape_colored_line(const char *text, size_t length, int size,
                                        int bold, int italic, int rgb, int alpha) {
    @autoreleasepool {
        CFAttributedStringRef attributed =
            nui_attributed_string(text, length, nui_font_for(size, bold, italic),
                                  rgb, alpha);
        if (!attributed) return NULL;
        CTLineRef line = CTLineCreateWithAttributedString(attributed);
        CFRelease(attributed);
        return line;
    }
}

static uint64_t nui_line_hash(const char *text, size_t length,
                              int size, int bold, int italic) {
    return nui_hash_mix(1469598103934665603ULL, text, length) +
           size * 7ULL + (unsigned)bold * 3ULL + (unsigned)italic;
}

static size_t nui_line_slot(uint64_t hash, size_t length) {
    return length <= 32
        ? hash % NU_SHORT_LINE_CACHE
        : NU_SHORT_LINE_CACHE + hash % (NU_LINE_CACHE - NU_SHORT_LINE_CACHE);
}

static void nui_remember_line(nu_line_cache_t *cached, uint64_t hash,
                               const char *text, size_t length, int size,
                               int bold, int italic, CTLineRef line, CGFloat ascent) {
    if (length > 1024) return;
    char *copy = strndup(text, length);
    if (!copy) return;
    free(cached->text);
    if (cached->line) CFRelease(cached->line);
    *cached = (nu_line_cache_t){hash, size, bold, italic, 0, -1, copy,
                                CFRetain(line), ascent};
}

static void nui_remember_colored_line(nu_line_cache_t *cached, uint64_t hash,
                                      const char *text, size_t length, int size,
                                      int bold, int italic, int rgb, int alpha,
                                      CTLineRef line, CGFloat ascent) {
    if (length > 1024) return;
    char *copy = strndup(text, length);
    if (!copy) return;
    free(cached->text);
    if (cached->line) CFRelease(cached->line);
    *cached = (nu_line_cache_t){hash, size, bold, italic, rgb, alpha, copy,
                                CFRetain(line), ascent};
}

static CTLineRef nui_make_line(const char *text, int size, int bold, int italic,
                               CGFloat *ascent) {
    if (ascent) *ascent = 0;
    if (!text || !text[0] || size <= 0) return NULL;
    size_t length = strlen(text);
    uint64_t hash = nui_line_hash(text, length, size, bold, italic);
    nu_line_cache_t *cached = &g_lines[nui_line_slot(hash, length)];
    if (cached->text && cached->hash == hash && cached->size == size &&
        cached->bold == bold && cached->italic == italic &&
        strcmp(cached->text, text) == 0) {
        if (ascent) *ascent = cached->ascent;
        return CFRetain(cached->line);
    }
    CTLineRef line = nui_shape_line(text, length, size, bold, italic);
    if (!line) return NULL;
    CGFloat line_ascent = 0;
    CTLineGetTypographicBounds(line, &line_ascent, NULL, NULL);
    if (ascent) *ascent = line_ascent;
    nui_remember_line(cached, hash, text, length, size, bold, italic, line, line_ascent);
    return line;
}

static uint64_t nui_colored_line_hash(const char *text, size_t length, int size,
                                      int bold, int italic, int rgb, int alpha) {
    int fields[2] = {rgb, alpha};
    return nui_hash_mix(nui_line_hash(text, length, size, bold, italic), fields,
                        sizeof(fields));
}

// Drawing counterpart of nui_make_line: the line carries its own foreground
// color so CTLineDraw reproduces the theme color instead of CoreText's black
// fallback. The color is part of the cache key, so the same string drawn in
// different colors never reuses the wrong line.
static CTLineRef nui_make_colored_line(const char *text, int size, int bold,
                                       int italic, int rgb, int alpha,
                                       CGFloat *ascent) {
    if (ascent) *ascent = 0;
    if (!text || !text[0] || size <= 0) return NULL;
    if (alpha < 0) alpha = 0;
    if (alpha > 255) alpha = 255;
    size_t length = strlen(text);
    uint64_t hash = nui_colored_line_hash(text, length, size, bold, italic, rgb, alpha);
    nu_line_cache_t *cached = &g_color_lines[nui_line_slot(hash, length)];
    if (cached->text && cached->hash == hash && cached->size == size &&
        cached->bold == bold && cached->italic == italic && cached->rgb == rgb &&
        cached->alpha == alpha && strcmp(cached->text, text) == 0) {
        if (ascent) *ascent = cached->ascent;
        return CFRetain(cached->line);
    }
    CTLineRef line = nui_shape_colored_line(text, length, size, bold, italic, rgb, alpha);
    if (!line) return NULL;
    CGFloat line_ascent = 0;
    CTLineGetTypographicBounds(line, &line_ascent, NULL, NULL);
    if (ascent) *ascent = line_ascent;
    nui_remember_colored_line(cached, hash, text, length, size, bold, italic, rgb,
                              alpha, line, line_ascent);
    return line;
}

static void nui_typesetter_clear(nu_typesetter_cache_t *entry) {
    free(entry->text);
    if (entry->typesetter) CFRelease(entry->typesetter);
    memset(entry, 0, sizeof(*entry));
}

typedef struct {
    double width;
    CTLineRef line;
    CGFloat ascent;
} nu_wrap_candidate_t;

static nu_wrap_candidate_t nui_wrap_candidate(nu_typesetter_cache_t *entry,
                                               int start, int end) {
    uint64_t hash = entry->id * 0x9e3779b1ULL ^
                    (uint64_t)start * 0x85ebca77ULL ^ (uint64_t)end * 0xc2b2ae3dULL;
    size_t set = hash % (NU_WRAP_WIDTH_CACHE / NU_TEXT_CACHE_WAYS);
    nu_wrap_width_t *ways = &g_wrap_widths[set * NU_TEXT_CACHE_WAYS];
    for (int i = 0; i < NU_TEXT_CACHE_WAYS; i++) {
        nu_wrap_width_t *cached = &ways[i];
        if (cached->text_id == entry->id && cached->start == start && cached->end == end)
            return (nu_wrap_candidate_t){cached->width, NULL, 0};
    }
    // A paragraph range can have different spacing at either edge.
    CTLineRef line = nui_shape_line(entry->text + start, (size_t)(end - start),
                                    entry->size, entry->bold, 0);
    if (!line) return (nu_wrap_candidate_t){0};
    CGFloat ascent = 0;
    double width = CTLineGetTypographicBounds(line, &ascent, NULL, NULL);
    ways[g_wrap_width_next[set]] = (nu_wrap_width_t){entry->id, start, end, width};
    g_wrap_width_next[set] = (g_wrap_width_next[set] + 1) % NU_TEXT_CACHE_WAYS;
    return (nu_wrap_candidate_t){width, line, ascent};
}

static nu_typesetter_cache_t *nui_typesetter_for(const char *text, int length,
                                                 int size, int bold) {
    uint64_t hash = nui_hash_mix(1469598103934665603ULL, text, (size_t)length);
    size_t set = (hash + size * 7ULL + bold) % (NU_TYPESETTER_CACHE / NU_TEXT_CACHE_WAYS);
    nu_typesetter_cache_t *ways = &g_typesetters[set * NU_TEXT_CACHE_WAYS];
    nu_typesetter_cache_t *oldest = ways;
    for (int i = 0; i < NU_TEXT_CACHE_WAYS; i++) {
        nu_typesetter_cache_t *entry = &ways[i];
        if (entry->text && entry->hash == hash && entry->size == size &&
            entry->bold == bold && strcmp(entry->text, text) == 0)
            return entry;
        if (entry->id < oldest->id) oldest = entry;
    }
    CFAttributedStringRef attributed =
        nui_attributed_string(text, (size_t)length, nui_font_for(size, bold, 0),
                              0, -1);
    if (!attributed) return NULL;
    CTTypesetterRef typesetter = CTTypesetterCreateWithAttributedString(attributed);
    CFRelease(attributed);
    if (!typesetter) return NULL;
    char *copy = strdup(text);
    if (!copy) {
        CFRelease(typesetter);
        return NULL;
    }
    nui_typesetter_clear(oldest);
    oldest->text = copy;
    oldest->hash = hash;
    oldest->id = ++g_next_typesetter_id;
    oldest->size = size;
    oldest->bold = bold;
    oldest->typesetter = typesetter;
    return oldest;
}

static int nui_word_char(unsigned char c) {
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
           (c >= '0' && c <= '9');
}

const int *nu_wrap_text(const char *text, int length, int size, int bold,
                        int width, int *count) {
    *count = 0;
    if (length <= 0 || length >= NU_TEXT_BYTES_MAX || size <= 0 || width <= 0)
        return NULL;
    // Share the legacy grapheme handling for non-ASCII and control bytes,
    // including newlines and embedded NULs.
    for (int i = 0; i < length; i++) {
        if ((unsigned char)text[i] < 32 || (unsigned char)text[i] > 126) return NULL;
    }
    if (length <= 64) {
        CTLineRef line = nui_make_line(text, size, bold, 0, NULL);
        if (!line) return NULL;
        double natural = CTLineGetTypographicBounds(line, NULL, NULL, NULL);
        CFRelease(line);
        if (natural <= width) {
            g_single_wrap_end = length;
            *count = 1;
            return &g_single_wrap_end;
        }
    }

    nu_typesetter_cache_t *cached = nui_typesetter_for(text, length, size, bold);
    if (!cached) return NULL;
    for (int i = 0; i < NU_WRAPS_PER_TEXT; i++) {
        if (cached->wraps[i].width == width) {
            *count = cached->wraps[i].count;
            return cached->wraps[i].ends;
        }
    }
    nu_wrap_t *wrap = &cached->wraps[cached->next_wrap];
    cached->next_wrap = (cached->next_wrap + 1) % NU_WRAPS_PER_TEXT;
    wrap->width = width;
    wrap->count = 0;
    int start = 0;
    while (start < length && wrap->count < NU_WRAP_MAX_LINES) {
        CFIndex suggested = CTTypesetterSuggestClusterBreak(cached->typesetter, start, width);
        int end = start + (suggested > 0 ? (int)suggested : 1);
        if (end > length) end = length;
        nu_wrap_candidate_t selected = {0};
        while (end > start + 1) {
            nu_wrap_candidate_t candidate = nui_wrap_candidate(cached, start, end);
            if (candidate.width <= width) {
                selected = candidate;
                break;
            }
            if (candidate.line) CFRelease(candidate.line);
            end--;
        }
        while (end < length) {
            nu_wrap_candidate_t candidate = nui_wrap_candidate(cached, start, end + 1);
            if (candidate.width > width) {
                if (candidate.line) CFRelease(candidate.line);
                break;
            }
            if (selected.line) CFRelease(selected.line);
            selected = candidate;
            end++;
        }
        // Cluster breaks can land inside a word ("… windows, th|e"), so when
        // both sides of the break are word characters, back off to the last
        // space that still leaves one cluster in front of it. A break next to
        // punctuation or a space is already a word boundary and is kept, which
        // is why "… WebView,| and" is not shortened to "… browser,".
        if (end < length && end > start + 1 &&
            nui_word_char((unsigned char)text[end - 1]) &&
            nui_word_char((unsigned char)text[end])) {
            int back = end - 1;
            while (back > start && text[back] != ' ') back--;
            if (back > start && text[back] == ' ') {
                end = back + 1;
                if (selected.line) {
                    CFRelease(selected.line);
                    selected = (nu_wrap_candidate_t){0};
                }
            }
        }
        if (selected.line) {
            size_t bytes = (size_t)(end - start);
            uint64_t line_hash = nui_line_hash(text + start, bytes, size, bold, 0);
            nui_remember_line(&g_lines[nui_line_slot(line_hash, bytes)], line_hash,
                              text + start, bytes, size, bold, 0, selected.line, selected.ascent);
            CFRelease(selected.line);
        }
        wrap->ends[wrap->count++] = end;
        start = end;
    }
    if (start < length) wrap->count = 0;
    *count = wrap->count;
    return wrap->ends;
}

static uint64_t nui_glyph_font_key(CTFontRef font, int size, int bold) {
    CFStringRef name;
    char name_buffer[256];
    uint64_t hash = 1469598103934665603ULL;
    size_t length = 0;
    if (font) {
        name = CTFontCopyPostScriptName(font);
        if (name) {
            if (CFStringGetCString(name, name_buffer, sizeof(name_buffer),
                                   kCFStringEncodingUTF8)) {
                length = strlen(name_buffer);
            }
            CFRelease(name);
        }
    }
    hash = nui_hash_mix(hash, name_buffer, length);
    hash = nui_hash_mix(hash, &size, sizeof(size));
    hash = nui_hash_mix(hash, &bold, sizeof(bold));
    return hash;
}

static uint64_t nui_glyph_key(CTFontRef font, int size, int bold,
                              CGGlyph glyph) {
    return nui_hash_mix(nui_glyph_font_key(font, size, bold), &glyph,
                        sizeof(glyph));
}

static CGRect nui_glyph_bbox(CTFontRef font, CGGlyph glyph) {
    CGRect bbox = CGRectZero;
    if (!font) return bbox;
    CTFontGetBoundingRectsForGlyphs(font, kCTFontOrientationHorizontal, &glyph,
                                    &bbox, 1);
    return bbox;
}

static BOOL nui_glyph_has_ink(CTFontRef font, CGGlyph glyph, uint64_t key) {
    size_t slot = key % (sizeof(g_glyph_ink_keys) / sizeof(g_glyph_ink_keys[0]));
    if (key != 0 && g_glyph_ink_keys[slot] == key) return g_glyph_ink_values[slot];
    CGRect bbox = nui_glyph_bbox(font, glyph);
    BOOL visible = bbox.size.width > 0.01 && bbox.size.height > 0.01;
    g_glyph_ink_keys[slot] = key;
    g_glyph_ink_values[slot] = visible;
    return visible;
}

static int nui_rasterize_glyph(void *user, int scale, unsigned char **pixels,
                               int *width, int *height, float *quad_x,
                               float *quad_y, float *quad_width,
                               float *quad_height) {
    nu_glyph_request_t *request = (nu_glyph_request_t *) user;
    CGRect bbox;
    CGContextRef context;
    CGPoint position;
    int pixel_width;
    int pixel_height;
    int padding = 1;
    if (!request || !request->font || !pixels || !width || !height ||
        !quad_x || !quad_y || !quad_width || !quad_height || scale < 1) {
        return 0;
    }
    bbox = nui_glyph_bbox(request->font, request->glyph);
    if (bbox.size.width <= 0.01 || bbox.size.height <= 0.01) return 0;
    pixel_width = (int) ceil(bbox.size.width * scale);
    pixel_height = (int) ceil(bbox.size.height * scale);
    if (pixel_width < 1) pixel_width = 1;
    if (pixel_height < 1) pixel_height = 1;
    pixel_width += padding * 2;
    pixel_height += padding * 2;
    if (pixel_width > NU_ATLAS_MAX_SIZE || pixel_height > NU_ATLAS_MAX_SIZE) {
        return 0;
    }
    *pixels = (unsigned char *) calloc(
        (size_t) pixel_width * (size_t) pixel_height, 1);
    if (!*pixels) return 0;
    context = CGBitmapContextCreate(*pixels, (size_t) pixel_width,
                                    (size_t) pixel_height, 8,
                                    (size_t) pixel_width, NULL,
                                    (CGBitmapInfo) kCGImageAlphaOnly);
    if (!context) {
        free(*pixels);
        *pixels = NULL;
        return 0;
    }
    CGContextSetShouldAntialias(context, true);
    CGContextSetAllowsAntialiasing(context, true);
    CGContextSetShouldSmoothFonts(context, true);
    CGContextSetTextMatrix(context, CGAffineTransformIdentity);
    CGContextSetGrayFillColor(context, 1.0, 1.0);
    CGContextScaleCTM(context, scale, scale);
    position.x = -bbox.origin.x + padding / (CGFloat) scale;
    position.y = -bbox.origin.y + padding / (CGFloat) scale;
    CTFontDrawGlyphs(request->font, &request->glyph, &position, 1, context);
    CGContextRelease(context);
    *width = pixel_width;
    *height = pixel_height;
    *quad_x = (float) (bbox.origin.x * scale - padding);
    *quad_y = (float) (-(bbox.origin.y + bbox.size.height) * scale - padding);
    *quad_width = (float) pixel_width;
    *quad_height = (float) pixel_height;
    return 1;
}

// Color glyphs are rasterized into premultiplied RGBA rather than the shared
// R8 coverage atlas. The atlas cannot store color; CoreText color glyphs
// (Apple Color Emoji) keep their palette only through this path.
static int nui_rasterize_color_glyph(void *user, int scale,
                                     unsigned char **pixels, int *width,
                                     int *height, float *quad_x, float *quad_y,
                                     float *quad_width, float *quad_height) {
    nu_color_glyph_request_t *request = (nu_color_glyph_request_t *) user;
    CGRect bbox;
    CGContextRef context;
    CGColorSpaceRef color_space;
    CGPoint position;
    int pixel_width;
    int pixel_height;
    int padding = 1;
    if (!request || !request->font || !pixels || !width || !height ||
        !quad_x || !quad_y || !quad_width || !quad_height || scale < 1) {
        return 0;
    }
    bbox = nui_glyph_bbox(request->font, request->glyph);
    if (bbox.size.width <= 0.01 || bbox.size.height <= 0.01) return 0;
    pixel_width = (int) ceil(bbox.size.width * scale);
    pixel_height = (int) ceil(bbox.size.height * scale);
    if (pixel_width < 1) pixel_width = 1;
    if (pixel_height < 1) pixel_height = 1;
    pixel_width += padding * 2;
    pixel_height += padding * 2;
    if (pixel_width > NU_ATLAS_MAX_SIZE || pixel_height > NU_ATLAS_MAX_SIZE) {
        return 0;
    }
    *pixels = (unsigned char *) calloc(
        (size_t) pixel_width * (size_t) pixel_height * 4U, 1);
    if (!*pixels) return 0;
    color_space = CGColorSpaceCreateDeviceRGB();
    if (!color_space) {
        free(*pixels);
        *pixels = NULL;
        return 0;
    }
    context = CGBitmapContextCreate(
        *pixels, (size_t) pixel_width, (size_t) pixel_height, 8,
        (size_t) pixel_width * 4U, color_space,
        (CGBitmapInfo) kCGImageAlphaPremultipliedLast |
            (CGBitmapInfo) kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(color_space);
    if (!context) {
        free(*pixels);
        *pixels = NULL;
        return 0;
    }
    CGContextSetShouldAntialias(context, true);
    CGContextSetAllowsAntialiasing(context, true);
    CGContextSetShouldSmoothFonts(context, true);
    CGContextSetTextMatrix(context, CGAffineTransformIdentity);
    CGContextScaleCTM(context, scale, scale);
    position.x = -bbox.origin.x + padding / (CGFloat) scale;
    position.y = -bbox.origin.y + padding / (CGFloat) scale;
    CTFontDrawGlyphs(request->font, &request->glyph, &position, 1, context);
    CGContextRelease(context);
    *width = pixel_width;
    *height = pixel_height;
    *quad_x = (float) (bbox.origin.x * scale - padding);
    *quad_y = (float) (-(bbox.origin.y + bbox.size.height) * scale - padding);
    *quad_width = (float) pixel_width;
    *quad_height = (float) pixel_height;
    return 1;
}

static void nui_color_cache_reset(void) {
    g_color_textures = nil;
    memset(g_color_glyphs, 0, sizeof(g_color_glyphs));
    g_color_glyph_count = 0;
    g_color_vertex_count = 0;
    g_color_batch_count = 0;
    g_color_quad_count = 0;
}

static int nui_color_cache_find(uint64_t key) {
    int i;
    for (i = 0; i < g_color_glyph_count; i++) {
        if (g_color_glyphs[i].used && g_color_glyphs[i].key == key) return i;
    }
    return -1;
}

// Returns a color-glyph cache slot, or -1 when the glyph has no drawable
// color coverage / the bounded cache is full. Cache entries own one RGBA
// texture; no color is synthesized when CoreText returns no color glyph.
static int nui_color_glyph_ensure(CTFontRef font, int size, int bold,
                                  CGGlyph glyph) {
    uint64_t key;
    int slot;
    int before;
    nu_color_glyph_request_t request;
    nu_color_glyph_t *entry;
    unsigned char *pixels = NULL;
    int width = 0;
    int height = 0;
    float quad_x = 0;
    float quad_y = 0;
    float quad_width = 0;
    float quad_height = 0;
    MTLTextureDescriptor *descriptor;
    id<MTLTexture> texture;
    if (!g_mtl_device || !font) return -1;
    key = nui_glyph_key(font, size, bold, glyph);
    slot = nui_color_cache_find(key);
    if (slot >= 0) return slot;
    if (g_color_glyph_count >= NU_COLOR_GLYPH_CACHE) return -1;
    request.font = font;
    request.glyph = glyph;
    if (!nui_rasterize_color_glyph(&request, g_pixel_scale, &pixels, &width,
                                   &height, &quad_x, &quad_y, &quad_width,
                                   &quad_height)) {
        free(pixels);
        return -1;
    }
    descriptor = [MTLTextureDescriptor
        texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                     width:(NSUInteger) width
                                    height:(NSUInteger) height
                                 mipmapped:NO];
    descriptor.usage = MTLTextureUsageShaderRead;
    texture = [g_mtl_device newTextureWithDescriptor:descriptor];
    if (!texture) {
        free(pixels);
        return -1;
    }
    texture.label = @"NaxUI color glyph";
    [texture replaceRegion:MTLRegionMake2D(0, 0, (NSUInteger) width,
                                           (NSUInteger) height)
                mipmapLevel:0
                  withBytes:pixels
                bytesPerRow:(NSUInteger) width * 4U];
    free(pixels);
    if (!g_color_textures) g_color_textures = [NSMutableArray array];
    if (!g_color_textures) return -1;
    before = g_color_glyph_count;
    entry = &g_color_glyphs[g_color_glyph_count++];
    entry->key = key;
    entry->width = width;
    entry->height = height;
    entry->quad_x = quad_x;
    entry->quad_y = quad_y;
    entry->texture_slot = before;
    entry->used = 1;
    [g_color_textures addObject:texture];
    (void) quad_width;
    (void) quad_height;
    return before;
}

static int nui_atlas_init(void) {
    if (g_glyph_atlas) return 1;
    g_glyph_atlas = nu_glyph_atlas_create(
        NU_ATLAS_INITIAL_SIZE, NU_ATLAS_INITIAL_SIZE, NU_ATLAS_MAX_SIZE,
        g_pixel_scale);
    return g_glyph_atlas != NULL;
}

static void nui_atlas_shutdown(void) {
    g_mtl_atlas_texture = nil;
    g_mtl_atlas_texture_width = 0;
    g_mtl_atlas_texture_height = 0;
    if (g_glyph_atlas) {
        nu_glyph_atlas_destroy(g_glyph_atlas);
        g_glyph_atlas = NULL;
    }
    g_glyph_vertex_count = 0;
    g_glyph_batch_count = 0;
    g_glyph_quad_count = 0;
    nui_color_cache_reset();
}

static void nui_release_text_commands(void) {
    for (int i = 0; i < g_text_command_count; i++) {
        CFRelease(g_text_commands[i].line);
        g_text_commands[i].line = NULL;
    }
    g_text_command_count = 0;
    g_frame_text_signature = 0;
}

static void nui_clear_text_commands(void) {
    nui_release_text_commands();
    g_text_frame_software = 0;
    g_glyph_vertex_count = 0;
    g_glyph_batch_count = 0;
    g_glyph_quad_count = 0;
}

#ifdef NAXUI_MACOS_TEST_CONTROL
static void nui_hash_text_command(const nu_text_command_t *command,
                                  const char *text, size_t length) {
    if (g_text_command_count == 0) g_queued_text_signature = 1469598103934665603ULL;
    const int fields[] = {command->x, command->y, command->size, command->bold,
                          command->italic, command->rgb, command->alpha,
                          command->clip_x, command->clip_y, command->clip_w,
                          command->clip_h};
    g_queued_text_signature = nui_hash_mix(g_queued_text_signature, text, length);
    g_queued_text_signature = nui_hash_mix(g_queued_text_signature, fields, sizeof(fields));
}
#endif

static void nui_draw_shaped_text(nu_surface_t *surface, CTLineRef line,
                                 CGFloat ascent, int x, int y, int rgb,
                                 int alpha, CGRect clip) {
    nui_begin_raster_draw(surface);
    CGContextSaveGState(surface->ctx);
    nui_clip_for_text(surface->ctx, surface, clip);
    nui_set_fill(surface->ctx, rgb, alpha);
    CGContextSetTextMatrix(surface->ctx, CGAffineTransformMakeScale(1, -1));
    CGContextSetTextPosition(surface->ctx, x, y + ascent);
    CTLineDraw(line, surface->ctx);
    CGContextRestoreGState(surface->ctx);
}

static void nui_draw_text_on_surface(nu_surface_t *surface, int x, int y,
                                     const char *text, int size, int bold,
                                     int italic,
                                     int rgb, int alpha, CGRect clip) {
    CTLineRef line;
    CGFloat ascent;
    if (!surface || !surface->ctx || !text || !text[0] || alpha <= 0) return;
    line = nui_make_colored_line(text, size, bold, italic, rgb, alpha, &ascent);
    if (!line) return;
    nui_draw_shaped_text(surface, line, ascent, x, y, rgb, alpha, clip);
    CFRelease(line);
}

static void nui_flush_text_commands_software(void) {
    for (int i = 0; i < g_text_command_count; i++) {
        const nu_text_command_t *command = &g_text_commands[i];
        CGRect clip = CGRectMake(command->clip_x, command->clip_y,
                                 command->clip_w, command->clip_h);
        nui_draw_shaped_text(&g_back, command->line, command->ascent,
                             command->x, command->y, command->rgb, command->alpha, clip);
    }
    nui_release_text_commands();
}

static void nui_emit_glyph_quad(const nu_glyph_atlas_entry_t *entry,
                                float left, float top, float r, float g,
                                float b, float a) {
    nu_glyph_vertex_t *v;
    int atlas_width = nu_glyph_atlas_width(g_glyph_atlas);
    int atlas_height = nu_glyph_atlas_height(g_glyph_atlas);
    float u0 = (float) entry->x / atlas_width;
    float v0 = (float) entry->y / atlas_height;
    float u1 = (float) (entry->x + entry->width) / atlas_width;
    float v1 = (float) (entry->y + entry->height) / atlas_height;
    float right = left + entry->quad_width;
    float bottom = top + entry->quad_height;
    if (g_glyph_vertex_count + 6 > NU_GLYPH_QUAD_MAX * 6) return;
    v = &g_glyph_vertices[g_glyph_vertex_count];
    v[0] = (nu_glyph_vertex_t) {left, top, u0, v0, r, g, b, a};
    v[1] = (nu_glyph_vertex_t) {right, top, u1, v0, r, g, b, a};
    v[2] = (nu_glyph_vertex_t) {left, bottom, u0, v1, r, g, b, a};
    v[3] = (nu_glyph_vertex_t) {left, bottom, u0, v1, r, g, b, a};
    v[4] = (nu_glyph_vertex_t) {right, top, u1, v0, r, g, b, a};
    v[5] = (nu_glyph_vertex_t) {right, bottom, u1, v1, r, g, b, a};
    g_glyph_vertex_count += 6;
}

static int nui_emit_color_quad(const nu_color_glyph_t *glyph, float left,
                               float top, float alpha) {
    nu_glyph_vertex_t *v;
    float right;
    float bottom;
    if (!glyph || g_color_vertex_count + 6 > NU_COLOR_QUAD_MAX * 6) return 0;
    right = left + glyph->width;
    bottom = top + glyph->height;
    v = &g_color_vertices[g_color_vertex_count];
    v[0] = (nu_glyph_vertex_t) {left, top, 0.0f, 0.0f, 1.0f, 1.0f, 1.0f,
                                alpha};
    v[1] = (nu_glyph_vertex_t) {right, top, 1.0f, 0.0f, 1.0f, 1.0f, 1.0f,
                                alpha};
    v[2] = (nu_glyph_vertex_t) {left, bottom, 0.0f, 1.0f, 1.0f, 1.0f, 1.0f,
                                alpha};
    v[3] = (nu_glyph_vertex_t) {left, bottom, 0.0f, 1.0f, 1.0f, 1.0f, 1.0f,
                                alpha};
    v[4] = (nu_glyph_vertex_t) {right, top, 1.0f, 0.0f, 1.0f, 1.0f, 1.0f,
                                alpha};
    v[5] = (nu_glyph_vertex_t) {right, bottom, 1.0f, 1.0f, 1.0f, 1.0f, 1.0f,
                                alpha};
    g_color_vertex_count += 6;
    return 1;
}

static int nui_same_clip(const nu_glyph_batch_t *batch,
                         const nu_text_command_t *command) {
    return batch->clip_x == command->clip_x &&
           batch->clip_y == command->clip_y &&
           batch->clip_w == command->clip_w &&
           batch->clip_h == command->clip_h;
}

static void nui_start_glyph_batch(const nu_text_command_t *command) {
    nu_glyph_batch_t *batch;
    if (g_glyph_batch_count >= NU_GLYPH_BATCH_MAX) return;
    batch = &g_glyph_batches[g_glyph_batch_count++];
    batch->start = g_glyph_vertex_count;
    batch->count = 0;
    batch->clip_x = command->clip_x;
    batch->clip_y = command->clip_y;
    batch->clip_w = command->clip_w;
    batch->clip_h = command->clip_h;
}

static int nui_color_batch_matches(const nu_color_batch_t *batch,
                                   const nu_text_command_t *command,
                                   int texture_slot) {
    return batch->clip_x == command->clip_x &&
           batch->clip_y == command->clip_y &&
           batch->clip_w == command->clip_w &&
           batch->clip_h == command->clip_h &&
           batch->texture_slot == texture_slot;
}

static int nui_start_color_batch(const nu_text_command_t *command,
                                 int texture_slot) {
    nu_color_batch_t *batch;
    if (g_color_batch_count >= NU_COLOR_BATCH_MAX) return 0;
    batch = &g_color_batches[g_color_batch_count++];
    batch->start = g_color_vertex_count;
    batch->count = 0;
    batch->clip_x = command->clip_x;
    batch->clip_y = command->clip_y;
    batch->clip_w = command->clip_w;
    batch->clip_h = command->clip_h;
    batch->texture_slot = texture_slot;
    return 1;
}

// Returns 1 on success, 0 on a hard fallback, and 2 when the atlas hit its
// maximum size and needs a reset/replay.
static int nui_build_glyph_quads(void) {
    id last_font = nil;
    int last_size = 0;
    int last_bold = 0;
    uint64_t font_key = 0;
    BOOL color_run = NO;
    int scale = g_pixel_scale;
    g_glyph_vertex_count = 0;
    g_glyph_batch_count = 0;
    g_glyph_quad_count = 0;
    g_color_vertex_count = 0;
    g_color_batch_count = 0;
    g_color_quad_count = 0;
    if (!g_glyph_atlas) return 0;
    for (int command_index = 0; command_index < g_text_command_count; command_index++) {
        nu_text_command_t *command = &g_text_commands[command_index];
        if (command->clip_w <= 0 || command->clip_h <= 0) continue;
        CFArrayRef runs = CTLineGetGlyphRuns(command->line);
        float r = ((command->rgb >> 16) & 0xff) / 255.0f;
        float g = ((command->rgb >> 8) & 0xff) / 255.0f;
        float b = (command->rgb & 0xff) / 255.0f;
        float alpha = command->alpha / 255.0f;
        float clip_left = command->clip_x * (float)scale;
        float clip_top = command->clip_y * (float)scale;
        float clip_right = clip_left + command->clip_w * (float)scale;
        float clip_bottom = clip_top + command->clip_h * (float)scale;
        for (CFIndex run_index = 0; run_index < CFArrayGetCount(runs); run_index++) {
            CTRunRef run = (CTRunRef) CFArrayGetValueAtIndex(runs, run_index);
            CFIndex glyph_count = CTRunGetGlyphCount(run);
            CTFontRef run_font = (CTFontRef) CFDictionaryGetValue(
                (CFDictionaryRef) CTRunGetAttributes(run),
                kCTFontAttributeName);
            if (last_font != (__bridge id)run_font ||
                last_size != command->size || last_bold != command->bold) {
                last_font = (__bridge id)run_font;
                last_size = command->size;
                last_bold = command->bold;
                font_key = nui_glyph_font_key(run_font, last_size, last_bold);
                color_run = (CTFontGetSymbolicTraits(run_font) & kCTFontTraitColorGlyphs) != 0;
            }
            CFIndex offset;
            for (offset = 0; offset < glyph_count; offset += 128) {
                CGGlyph glyphs[128];
                CGPoint positions[128];
                CFIndex chunk = glyph_count - offset;
                CFIndex i;
                if (chunk > 128) chunk = 128;
                CTRunGetGlyphs(run, CFRangeMake(offset, chunk), glyphs);
                CTRunGetPositions(run, CFRangeMake(offset, chunk), positions);
                for (i = 0; i < chunk; i++) {
                    uint64_t key = nui_hash_mix(font_key, &glyphs[i], sizeof(glyphs[i]));
                    if (!nui_glyph_has_ink(run_font, glyphs[i], key)) continue;
                    float glyph_x = (float)((command->x + positions[i].x) * scale);
                    float glyph_y = (float)((command->y + command->ascent +
                                             positions[i].y) * scale);
                    if (color_run) {
                        int color_slot;
                        nu_color_glyph_t *color_glyph;
                        if (!g_mtl_color_pipeline) return 0;
                        color_slot = nui_color_glyph_ensure(
                            run_font, command->size, command->bold, glyphs[i]);
                        if (color_slot < 0) return 0;
                        color_glyph = &g_color_glyphs[color_slot];
                        float left = glyph_x + color_glyph->quad_x;
                        float top = glyph_y + color_glyph->quad_y;
                        if (left >= clip_right || top >= clip_bottom ||
                            left + color_glyph->width <= clip_left ||
                            top + color_glyph->height <= clip_top) continue;
                        if (g_color_batch_count == 0 ||
                            !nui_color_batch_matches(
                                &g_color_batches[g_color_batch_count - 1],
                                command, color_slot)) {
                            if (!nui_start_color_batch(command, color_slot)) return 0;
                        }
                        if (!nui_emit_color_quad(color_glyph, left, top, alpha)) return 0;
                        g_color_quad_count++;
                        {
                            nu_color_batch_t *batch =
                                &g_color_batches[g_color_batch_count - 1];
                            batch->count =
                                g_color_vertex_count - batch->start;
                        }
                        continue;
                    }
                    nu_glyph_request_t request;
                    nu_glyph_atlas_entry_t entry;
                    request.font = run_font;
                    request.glyph = glyphs[i];
                    if (!nu_glyph_atlas_ensure(g_glyph_atlas, key, &request,
                                               nui_rasterize_glyph, &entry)) {
                        if (!nu_glyph_atlas_grow(g_glyph_atlas)) return 2;
                        if (!nu_glyph_atlas_ensure(g_glyph_atlas, key,
                                                   &request,
                                                   nui_rasterize_glyph,
                                                   &entry)) return 0;
                    }
                    float left = glyph_x + entry.quad_x;
                    float top = glyph_y + entry.quad_y;
                    if (left >= clip_right || top >= clip_bottom ||
                        left + entry.quad_width <= clip_left ||
                        top + entry.quad_height <= clip_top) continue;
                    if (g_glyph_batch_count == 0 ||
                        !nui_same_clip(&g_glyph_batches[g_glyph_batch_count - 1],
                                       command)) {
                        nui_start_glyph_batch(command);
                        if (g_glyph_batch_count == 0 ||
                            !nui_same_clip(
                                &g_glyph_batches[g_glyph_batch_count - 1],
                                command)) return 0;
                    }
                    if (g_glyph_vertex_count + 6 > NU_GLYPH_QUAD_MAX * 6) return 0;
                    nui_emit_glyph_quad(&entry, left, top, r, g, b, alpha);
                    g_glyph_quad_count++;
                    {
                        nu_glyph_batch_t *batch =
                            &g_glyph_batches[g_glyph_batch_count - 1];
                        batch->count = g_glyph_vertex_count - batch->start;
                    }
                }
            }
        }
    }
    return 1;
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

static void nui_event_push_click(int window_id, int x, int y, int shift, int ctrl,
                                 int alt, int meta) {
    nu_event_t event;
    nui_event_clear(&event);
    event.code = 1;
    event.window_id = window_id;
    event.x = x;
    event.y = y;
    event.shift = shift ? 1 : 0;
    event.ctrl = ctrl ? 1 : 0;
    event.alt = alt ? 1 : 0;
    event.meta = meta ? 1 : 0;
    nui_event_push(&event);
}

static void nui_event_push_drag(int window_id, int x, int y, int shift, int ctrl,
                                int alt, int meta) {
    nu_event_t event;
    nui_event_clear(&event);
    event.code = 13;
    event.window_id = window_id;
    event.x = x;
    event.y = y;
    event.shift = shift ? 1 : 0;
    event.ctrl = ctrl ? 1 : 0;
    event.alt = alt ? 1 : 0;
    event.meta = meta ? 1 : 0;
    nui_event_push(&event);
}

static void nui_event_push_drag_end(int window_id) {
    nu_event_t event;
    nui_event_clear(&event);
    event.code = 12;
    event.window_id = window_id;
    nui_event_push(&event);
}

static void nui_event_push_key_ex(int window_id, int code, int key, int shift,
                                  int ctrl, int alt, int meta, int repeat) {
    nu_event_t event;
    nui_event_clear(&event);
    event.code = code;
    event.window_id = window_id;
    event.key = key;
    event.shift = shift ? 1 : 0;
    event.ctrl = ctrl ? 1 : 0;
    event.alt = alt ? 1 : 0;
    event.meta = meta ? 1 : 0;
    event.repeat = repeat ? 1 : 0;
    nui_event_push(&event);
}

static void nui_event_push_key(int window_id, int key, int shift, int ctrl, int alt) {
    nui_event_push_key_ex(window_id, 3, key, shift, ctrl, alt, 0, 0);
}

static void nui_key_token_clear(int window_id, unsigned short code) {
    if (window_id < 0 || window_id >= NU_MAX_WINDOWS || code >= 256) return;
    g_key_tokens[window_id][code] = 0;
}

static void nui_key_token_store(int window_id, unsigned short code, int token) {
    if (window_id < 0 || window_id >= NU_MAX_WINDOWS || code >= 256) return;
    g_key_tokens[window_id][code] = token;
}

static int nui_key_token_take(int window_id, unsigned short code) {
    int token;
    if (window_id < 0 || window_id >= NU_MAX_WINDOWS || code >= 256) return 0;
    token = g_key_tokens[window_id][code];
    g_key_tokens[window_id][code] = 0;
    return token;
}

static void nui_key_event_modifiers(NSEvent *event, int *shift, int *ctrl,
                                    int *alt, int *meta, int *repeat) {
    NSUInteger flags = event.modifierFlags;
    *shift = (flags & NSEventModifierFlagShift) ? 1 : 0;
    *ctrl = (flags & NSEventModifierFlagControl) ? 1 : 0;
    *alt = (flags & NSEventModifierFlagOption) ? 1 : 0;
    *meta = (flags & NSEventModifierFlagCommand) ? 1 : 0;
    *repeat = event.isARepeat ? 1 : 0;
}

static int nui_event_push_key_down(NSEvent *event, int window_id,
                                   unsigned short physical_code, int key) {
    int shift;
    int ctrl;
    int alt;
    int meta;
    int repeat;
    if (key == 0) return 0;
    nui_key_event_modifiers(event, &shift, &ctrl, &alt, &meta, &repeat);
    nui_key_token_store(window_id, physical_code, key);
    nui_event_push_key_ex(window_id, 3, key, shift, ctrl, alt, meta, repeat);
    return 1;
}

static int nui_event_push_key_up(NSEvent *event, int window_id,
                                 unsigned short physical_code) {
    int key;
    int shift;
    int ctrl;
    int alt;
    int meta;
    int repeat;
    key = nui_key_token_take(window_id, physical_code);
    if (key == 0) return 0;
    nui_key_event_modifiers(event, &shift, &ctrl, &alt, &meta, &repeat);
    nui_event_push_key_ex(window_id, NU_EVENT_KEY_UP, key, shift, ctrl, alt,
                          meta, 0);
    return 1;
}

static void nui_event_push_text(int window_id, const char *text) {
    nu_event_t event;
    if (!text || !text[0]) return;
#ifdef NAXUI_MACOS_TEST_CONTROL
    fprintf(stderr, "SMOKE text-push text=%s\n", text);
    fflush(stderr);
#endif
    nui_event_clear(&event);
    snprintf(event.text, sizeof(event.text), "%s", text);
    event.code = 4;
    event.window_id = window_id;
    nui_event_push(&event);
}

static void nui_event_push_resize(int window_id, int width, int height) {
    nu_event_t event;
    if (width < 1 || height < 1) return;
    if (g_queue_count > 0) {
        int previous = (g_queue_tail + NU_EVENT_QUEUE - 1) % NU_EVENT_QUEUE;
        if (g_queue[previous].code == 7 &&
            g_queue[previous].window_id == window_id) {
            g_queue[previous].width = width;
            g_queue[previous].height = height;
            return;
        }
    }
    nui_event_clear(&event);
    event.code = 7;
    event.window_id = window_id;
    event.width = width;
    event.height = height;
    nui_event_push(&event);
}

static void nui_event_push_close(int window_id) {
    nu_event_t event;
    nui_event_clear(&event);
    event.code = 2;
    event.window_id = window_id;
    nui_event_push(&event);
}

static void nui_event_push_scroll(int window_id, int x, int y, int amount,
                                 int amount_x) {
    nu_event_t event;
    nui_event_clear(&event);
    event.code = 5;
    event.window_id = window_id;
    event.x = x;
    event.y = y;
    event.scroll = amount;
    event.scroll_x = amount_x;
    nui_event_push(&event);
}

static void nui_event_push_desktop(int window_id, int token, int kind) {
    nu_event_t event;
    nui_event_clear(&event);
    event.code = 11;
    event.window_id = window_id;
    event.key = token;
    event.scroll = kind;
    nui_event_push(&event);
}

static void nui_event_push_lifecycle(int code, int window_id) {
    nu_event_t event;
    nui_event_clear(&event);
    event.code = code;
    event.window_id = window_id;
    nui_event_push(&event);
}

static void nui_event_push_pointer_move(int window_id, int x, int y) {
    nu_event_t event;
    if (g_queue_count > 0) {
        int previous = (g_queue_tail + NU_EVENT_QUEUE - 1) % NU_EVENT_QUEUE;
        if (g_queue[previous].code == NU_EVENT_POINTER_MOVE &&
            g_queue[previous].window_id == window_id) {
            g_queue[previous].x = x;
            g_queue[previous].y = y;
            return;
        }
    }
    nui_event_clear(&event);
    event.code = NU_EVENT_POINTER_MOVE;
    event.window_id = window_id;
    event.x = x;
    event.y = y;
    nui_event_push(&event);
}

static void nui_event_push_pointer_leave(int window_id) {
    nu_event_t event;
    nui_event_clear(&event);
    event.code = NU_EVENT_POINTER_LEAVE;
    event.window_id = window_id;
    nui_event_push(&event);
}

static void nui_event_push_pointer_blur(int window_id) {
    nu_event_t event;
    nui_event_clear(&event);
    event.code = NU_EVENT_POINTER_BLUR;
    event.window_id = window_id;
    nui_event_push(&event);
}

static void nui_event_push_quit(void) {
    nu_event_t event;
    nui_event_clear(&event);
    event.code = NU_EVENT_QUIT;
    event.window_id = -1;
    nui_event_push(&event);
}

static void nui_event_push_paste(int window_id, const char *text) {
    nu_event_t event;
    if (!text || !text[0]) return;
    nui_event_clear(&event);
    snprintf(event.text, sizeof(event.text), "%s", text);
    event.code = 6;
    event.window_id = window_id;
    nui_event_push(&event);
}

static void nui_event_push_redraw(int window_id) {
    nu_event_t event;
    int i;
    for (i = 0; i < g_queue_count; i++) {
        int at = (g_queue_head + i) % NU_EVENT_QUEUE;
        if (g_queue[at].code == NU_EVENT_REDRAW &&
            g_queue[at].window_id == window_id) return;
    }
    nui_event_clear(&event);
    event.code = NU_EVENT_REDRAW;
    event.window_id = window_id;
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
    nui_rasterize_background(surface);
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

static unsigned long long nui_frame_hash(void) {
    unsigned long long hash = nui_framebuffer_hash();
    hash ^= g_frame_text_signature;
    hash *= 1099511628211ULL;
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
    nui_rasterize_background(surface);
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
    int window_id = nui_active_window_id();
    g_preedit_active = 0;
    g_preedit_text[0] = 0;
    g_preedit_caret = 0;
    g_preedit_caret_utf16 = 0;
    g_preedit_utf16_len = 0;
    if (redraw && window_id >= 0) nui_event_push_redraw(window_id);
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
    {
        int window_id = nui_active_window_id();
        if (window_id >= 0) nui_event_push_redraw(window_id);
    }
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
            "struct NaxGlyphIn { float2 position [[attribute(0)]];"
            " float2 uv [[attribute(1)]];"
            " float4 color [[attribute(2)]]; };\n"
            "struct NaxGlyphOut { float4 position [[position]];"
            " float2 uv; float4 color; };\n"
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
            "vertex NaxGlyphOut nax_glyph_vertex(NaxGlyphIn in [[stage_in]],"
            " constant float2 &drawable [[buffer(1)]]) {\n"
            "  NaxGlyphOut out;\n"
            "  float2 ndc = float2((in.position.x / drawable.x) * 2.0 - 1.0,"
            " 1.0 - (in.position.y / drawable.y) * 2.0);\n"
            "  out.position = float4(ndc, 0.0, 1.0);\n"
            "  out.uv = in.uv; out.color = in.color; return out;\n"
            "}\n"
            "fragment float4 nax_glyph_fragment(NaxGlyphOut in [[stage_in]],"
            " texture2d<float> atlas [[texture(0)]]) {\n"
            "  constexpr sampler s(coord::normalized, filter::nearest,"
            " address::clamp_to_edge);\n"
            "  float a = atlas.sample(s, in.uv).r * in.color.a;\n"
            "  return float4(in.color.rgb, a);\n"
            "}\n"
            "fragment float4 nax_color_fragment(NaxGlyphOut in [[stage_in]],"
            " texture2d<float> color [[texture(0)]]) {\n"
            "  constexpr sampler s(coord::normalized, filter::nearest,"
            " address::clamp_to_edge);\n"
            "  float4 sample_value = color.sample(s, in.uv);\n"
            "  return float4(sample_value.rgb * in.color.a,"
            " sample_value.a * in.color.a);\n"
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

static id<MTLRenderPipelineState> nui_metal_make_glyph_pipeline(
    id<MTLDevice> device, id<MTLLibrary> library,
    MTLPixelFormat pixel_format, NSString *fragment_name,
    BOOL premultiplied) {
    MTLRenderPipelineDescriptor *descriptor;
    MTLVertexDescriptor *vertex_descriptor;
    id<MTLFunction> vertex_function;
    id<MTLFunction> fragment_function;
    NSError *error = nil;
    id<MTLRenderPipelineState> pipeline;
    if (!device || !library || !fragment_name) return nil;
    vertex_function = [library newFunctionWithName:@"nax_glyph_vertex"];
    fragment_function = [library newFunctionWithName:fragment_name];
    if (!vertex_function || !fragment_function) return nil;
    vertex_descriptor = [MTLVertexDescriptor vertexDescriptor];
    vertex_descriptor.attributes[0].format = MTLVertexFormatFloat2;
    vertex_descriptor.attributes[0].offset = 0;
    vertex_descriptor.attributes[0].bufferIndex = 0;
    vertex_descriptor.attributes[1].format = MTLVertexFormatFloat2;
    vertex_descriptor.attributes[1].offset = 8;
    vertex_descriptor.attributes[1].bufferIndex = 0;
    vertex_descriptor.attributes[2].format = MTLVertexFormatFloat4;
    vertex_descriptor.attributes[2].offset = 16;
    vertex_descriptor.attributes[2].bufferIndex = 0;
    vertex_descriptor.layouts[0].stride = sizeof(nu_glyph_vertex_t);
    vertex_descriptor.layouts[0].stepFunction =
        MTLVertexStepFunctionPerVertex;
    descriptor = [[MTLRenderPipelineDescriptor alloc] init];
    descriptor.label = premultiplied ? @"NaxUI color glyphs"
                                     : @"NaxUI glyph atlas";
    descriptor.vertexFunction = vertex_function;
    descriptor.fragmentFunction = fragment_function;
    descriptor.vertexDescriptor = vertex_descriptor;
    descriptor.colorAttachments[0].pixelFormat = pixel_format;
    descriptor.colorAttachments[0].blendingEnabled = YES;
    descriptor.colorAttachments[0].sourceRGBBlendFactor =
        premultiplied ? MTLBlendFactorOne : MTLBlendFactorSourceAlpha;
    descriptor.colorAttachments[0].destinationRGBBlendFactor =
        MTLBlendFactorOneMinusSourceAlpha;
    descriptor.colorAttachments[0].sourceAlphaBlendFactor = MTLBlendFactorOne;
    descriptor.colorAttachments[0].destinationAlphaBlendFactor =
        MTLBlendFactorOneMinusSourceAlpha;
    pipeline = [device newRenderPipelineStateWithDescriptor:descriptor
                                                    error:&error];
    if (!pipeline && error) {
        fprintf(stderr, "[NaxUI] Metal glyph pipeline error: %s\n",
                error.localizedDescription.UTF8String);
    }
    return pipeline;
}

static void nui_metal_fail(const char *reason) {
    const char *value = reason && reason[0] ? reason : "metal-unavailable";
    NaxUIWindowContext *ctx = nui_active_context();
    snprintf(g_mtl_reason, sizeof(g_mtl_reason), "%s", value);
    snprintf(g_present_reason, sizeof(g_present_reason), "%s", value);
    g_mtl_failed = 1;
    g_present_backend = NU_PRESENT_COREGRAPHICS;
    if (ctx.view && ctx.metalLayer && ctx.view.layer == ctx.metalLayer) {
        [ctx.view setWantsLayer:NO];
        ctx.view.layer = nil;
    }
    ctx.metalLayer = nil;
    printf("RENDER backend=coregraphics fallback=1 reason=%s\n", value);
    fflush(stdout);
}

static int nui_metal_init(void) {
    const char *forced;
    NSError *error = nil;
    MTLTextureDescriptor *descriptor;
    if (g_mtl_ready) return 1;
    if (g_mtl_failed) return 0;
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
    g_mtl_glyph_pipeline = nui_metal_make_glyph_pipeline(
        g_mtl_device, g_mtl_library, MTLPixelFormatBGRA8Unorm,
        @"nax_glyph_fragment", NO);
    if (!g_mtl_glyph_pipeline) {
        nui_metal_fail("no-glyph-pipeline");
        return 0;
    }
    g_mtl_color_pipeline = nui_metal_make_glyph_pipeline(
        g_mtl_device, g_mtl_library, MTLPixelFormatBGRA8Unorm,
        @"nax_color_fragment", YES);
    if (!g_mtl_color_pipeline) {
        nui_metal_fail("no-color-glyph-pipeline");
        return 0;
    }
    if (!nui_atlas_init()) {
        nui_metal_fail("no-glyph-atlas");
        return 0;
    }
    descriptor = [MTLTextureDescriptor
        texture2DDescriptorWithPixelFormat:MTLPixelFormatR8Unorm
                                     width:NU_ATLAS_INITIAL_SIZE
                                    height:NU_ATLAS_INITIAL_SIZE
                                 mipmapped:NO];
    descriptor.usage = MTLTextureUsageShaderRead;
    g_mtl_atlas_texture = [g_mtl_device newTextureWithDescriptor:descriptor];
    if (!g_mtl_atlas_texture) {
        nui_metal_fail("no-atlas-texture");
        return 0;
    }
    g_mtl_atlas_texture_width = NU_ATLAS_INITIAL_SIZE;
    g_mtl_atlas_texture_height = NU_ATLAS_INITIAL_SIZE;
    g_mtl_ready = 1;
    g_mtl_failed = 0;
    g_mtl_reason[0] = 0;
    g_present_reason[0] = 0;
    printf("[NaxUI] render candidate=metal device=%s\n", g_mtl_device_name);
    fflush(stdout);
    return 1;
}

static int nui_metal_window_init(NaxUIWindowContext *ctx) {
    MTLTextureDescriptor *descriptor;
    if (!g_mtl_ready || g_mtl_failed || !ctx || !ctx.window || !ctx.view) {
        return 0;
    }
    if (!ctx.metalLayer) {
        ctx.metalLayer = [CAMetalLayer layer];
        ctx.metalLayer.device = g_mtl_device;
        ctx.metalLayer.pixelFormat = MTLPixelFormatBGRA8Unorm;
        ctx.metalLayer.framebufferOnly = YES;
        ctx.metalLayer.opaque = YES;
        ctx.metalLayer.contentsScale = ctx->pixel_scale;
    }
    if (!ctx.metalTexture) {
        descriptor = [MTLTextureDescriptor
            texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                         width:1
                                        height:1
                                     mipmapped:NO];
        descriptor.usage = MTLTextureUsageShaderRead;
        ctx.metalTexture = [g_mtl_device newTextureWithDescriptor:descriptor];
        if (!ctx.metalTexture) {
            nui_metal_fail("no-source-texture");
            return 0;
        }
        ctx.metalTextureWidth = 1;
        ctx.metalTextureHeight = 1;
        ctx.metalBackgroundHashValid = NO;
    }
    ctx.metalLayer.frame = ctx.view.bounds;
    ctx.metalLayer.contentsScale = ctx->pixel_scale;
    [ctx.view setLayer:ctx.metalLayer];
    [ctx.view setWantsLayer:YES];
    return 1;
}

static void nui_metal_window_shutdown(NaxUIWindowContext *ctx) {
    if (!ctx) return;
    if (ctx.view && ctx.metalLayer && ctx.view.layer == ctx.metalLayer) {
        [ctx.view setWantsLayer:NO];
        ctx.view.layer = nil;
    }
    ctx.metalLayer = nil;
    ctx.metalTexture = nil;
    ctx.metalTextureWidth = 0;
    ctx.metalTextureHeight = 0;
    ctx.metalBackgroundHashValid = NO;
}

static void nui_metal_shutdown(void) {
    nui_clear_text_commands();
    for (int i = 0; i < NU_MAX_WINDOWS; i++) {
        nui_metal_window_shutdown(g_windows[i]);
    }
    g_mtl_pipeline = nil;
    g_mtl_glyph_pipeline = nil;
    g_mtl_color_pipeline = nil;
    g_mtl_glyph_buffer = nil;
    g_mtl_color_buffer = nil;
    nui_color_cache_reset();
    g_mtl_library = nil;
    g_mtl_queue = nil;
    g_mtl_device = nil;
    g_mtl_ready = 0;
    g_mtl_failed = 0;
    nui_atlas_shutdown();
}

static uint64_t nui_background_hash(const nu_surface_t *surface,
                                    size_t width, size_t height,
                                    size_t stride) {
    const unsigned char *bytes;
    uint64_t hash = 1469598103934665603ULL;
    size_t row;
    if (!surface || !surface->ctx || width < 1 || height < 1) return 0;
    bytes = (const unsigned char *) CGBitmapContextGetData(surface->ctx);
    if (!bytes) return 0;
    hash = nui_hash_mix(hash, &width, sizeof(width));
    hash = nui_hash_mix(hash, &height, sizeof(height));
    for (row = 0; row < height; row++)
        hash = nui_hash_mix(hash, bytes + row * stride, width * 4U);
    return hash;
}

static int nui_metal_ensure_atlas_texture(void) {
    MTLTextureDescriptor *descriptor;
    int width;
    int height;
    if (!g_mtl_device || !g_glyph_atlas) return 0;
    width = nu_glyph_atlas_width(g_glyph_atlas);
    height = nu_glyph_atlas_height(g_glyph_atlas);
    if (width < 1 || height < 1) return 0;
    if (g_mtl_atlas_texture && g_mtl_atlas_texture_width == width &&
        g_mtl_atlas_texture_height == height) {
        return 1;
    }
    descriptor = [MTLTextureDescriptor
        texture2DDescriptorWithPixelFormat:MTLPixelFormatR8Unorm
                                     width:(NSUInteger) width
                                    height:(NSUInteger) height
                                 mipmapped:NO];
    descriptor.usage = MTLTextureUsageShaderRead;
    g_mtl_atlas_texture =
        [g_mtl_device newTextureWithDescriptor:descriptor];
    if (!g_mtl_atlas_texture) return 0;
    g_mtl_atlas_texture_width = width;
    g_mtl_atlas_texture_height = height;
    return 1;
}

static int nui_metal_upload_atlas(void) {
    int dirty_x;
    int dirty_y;
    int dirty_width;
    int dirty_height;
    int atlas_width;
    const unsigned char *pixels;
    if (!g_glyph_atlas || !g_mtl_ready) return 0;
    atlas_width = nu_glyph_atlas_width(g_glyph_atlas);
    nu_glyph_atlas_take_dirty(g_glyph_atlas, &dirty_x, &dirty_y,
                              &dirty_width, &dirty_height);
    if (dirty_width <= 0 || dirty_height <= 0) return 1;
    if (!nui_metal_ensure_atlas_texture()) {
        nui_metal_fail("no-atlas-texture");
        return 0;
    }
    pixels = nu_glyph_atlas_pixels(g_glyph_atlas);
    if (!pixels) {
        nui_metal_fail("no-atlas-pixels");
        return 0;
    }
    [g_mtl_atlas_texture
        replaceRegion:MTLRegionMake2D((NSUInteger) dirty_x,
                                      (NSUInteger) dirty_y,
                                      (NSUInteger) dirty_width,
                                      (NSUInteger) dirty_height)
          mipmapLevel:0
            withBytes:pixels + (size_t) dirty_y * (size_t) atlas_width +
                      (size_t) dirty_x
          bytesPerRow:(NSUInteger) atlas_width];
    g_atlas_upload_count++;
    g_atlas_upload_bytes +=
        (unsigned long long) dirty_width * (unsigned long long) dirty_height;
    return 1;
}

static int nui_metal_draw_glyph_quads(id<MTLRenderCommandEncoder> encoder,
                                      size_t width, size_t height) {
    float drawable_size[2];
    int i;
    if (g_glyph_vertex_count <= 0 || g_glyph_batch_count <= 0) return 1;
    if (!encoder || !g_mtl_glyph_pipeline || !g_mtl_glyph_buffer ||
        !g_mtl_atlas_texture) {
        return 0;
    }
    drawable_size[0] = (float) width;
    drawable_size[1] = (float) height;
    [encoder setRenderPipelineState:g_mtl_glyph_pipeline];
    [encoder setVertexBuffer:g_mtl_glyph_buffer offset:0 atIndex:0];
    [encoder setVertexBytes:drawable_size
                     length:sizeof(drawable_size)
                    atIndex:1];
    [encoder setFragmentTexture:g_mtl_atlas_texture atIndex:0];
    for (i = 0; i < g_glyph_batch_count; i++) {
        const nu_glyph_batch_t *batch = &g_glyph_batches[i];
        int clip_x = batch->clip_x * g_pixel_scale;
        int clip_y = batch->clip_y * g_pixel_scale;
        int clip_w = batch->clip_w * g_pixel_scale;
        int clip_h = batch->clip_h * g_pixel_scale;
        MTLScissorRect scissor;
        if (batch->count <= 0) continue;
        if (clip_x < 0) {
            clip_w += clip_x;
            clip_x = 0;
        }
        if (clip_y < 0) {
            clip_h += clip_y;
            clip_y = 0;
        }
        if (clip_x + clip_w > (int) width)
            clip_w = (int) width - clip_x;
        if (clip_y + clip_h > (int) height)
            clip_h = (int) height - clip_y;
        if (clip_w <= 0 || clip_h <= 0) continue;
        scissor.x = (NSUInteger) clip_x;
        scissor.y = (NSUInteger) clip_y;
        scissor.width = (NSUInteger) clip_w;
        scissor.height = (NSUInteger) clip_h;
        [encoder setScissorRect:scissor];
        [encoder drawPrimitives:MTLPrimitiveTypeTriangle
                    vertexStart:batch->start
                    vertexCount:batch->count];
    }
    return 1;
}

static int nui_metal_draw_color_quads(id<MTLRenderCommandEncoder> encoder,
                                      size_t width, size_t height) {
    float drawable_size[2];
    int i;
    if (g_color_vertex_count <= 0 || g_color_batch_count <= 0) return 1;
    if (!encoder || !g_mtl_color_pipeline || !g_mtl_color_buffer ||
        !g_color_textures) {
        return 0;
    }
    drawable_size[0] = (float) width;
    drawable_size[1] = (float) height;
    [encoder setRenderPipelineState:g_mtl_color_pipeline];
    [encoder setVertexBuffer:g_mtl_color_buffer offset:0 atIndex:0];
    [encoder setVertexBytes:drawable_size
                     length:sizeof(drawable_size)
                    atIndex:1];
    for (i = 0; i < g_color_batch_count; i++) {
        const nu_color_batch_t *batch = &g_color_batches[i];
        id<MTLTexture> texture;
        int clip_x = batch->clip_x * g_pixel_scale;
        int clip_y = batch->clip_y * g_pixel_scale;
        int clip_w = batch->clip_w * g_pixel_scale;
        int clip_h = batch->clip_h * g_pixel_scale;
        MTLScissorRect scissor;
        if (batch->count <= 0) continue;
        if (batch->texture_slot < 0 ||
            (NSUInteger) batch->texture_slot >= g_color_textures.count) {
            return 0;
        }
        texture = [g_color_textures objectAtIndex:
                       (NSUInteger) batch->texture_slot];
        if (!texture) return 0;
        if (clip_x < 0) {
            clip_w += clip_x;
            clip_x = 0;
        }
        if (clip_y < 0) {
            clip_h += clip_y;
            clip_y = 0;
        }
        if (clip_x + clip_w > (int) width)
            clip_w = (int) width - clip_x;
        if (clip_y + clip_h > (int) height)
            clip_h = (int) height - clip_y;
        if (clip_w <= 0 || clip_h <= 0) continue;
        scissor.x = (NSUInteger) clip_x;
        scissor.y = (NSUInteger) clip_y;
        scissor.width = (NSUInteger) clip_w;
        scissor.height = (NSUInteger) clip_h;
        [encoder setScissorRect:scissor];
        [encoder setFragmentTexture:texture atIndex:0];
        [encoder drawPrimitives:MTLPrimitiveTypeTriangle
                    vertexStart:batch->start
                    vertexCount:batch->count];
    }
    return 1;
}

static int nui_metal_upload_vertices(id<MTLBuffer> __strong *buffer,
                                     const nu_glyph_vertex_t *vertices, int count) {
    if (count == 0) return 1;
    NSUInteger bytes = (NSUInteger)count * sizeof(*vertices);
    if ((*buffer).length < bytes) {
        NSUInteger capacity = MAX((*buffer).length, 4096);
        while (capacity < bytes) capacity *= 2;
        id<MTLBuffer> resized = [g_mtl_device newBufferWithLength:capacity
                            options:MTLResourceStorageModeShared];
        if (!resized) return 0;
        *buffer = resized;
    }
    void *contents = (*buffer).contents;
    if (!contents) return 0;
    memcpy(contents, vertices, bytes);
    return 1;
}

static int nui_metal_present(void) {
    size_t width;
    size_t height;
    size_t stride;
    const void *bytes;
    uint64_t background_hash;
    int glyph_status;
    int frame_command_count;
    int frame_quad_count;
    int frame_atlas_width;
    int frame_atlas_height;
    int frame_atlas_glyphs;
#ifdef NAXUI_MACOS_TEST_CONTROL
    uint64_t frame_text_signature;
#endif
    id<CAMetalDrawable> drawable;
    id<MTLCommandBuffer> command_buffer;
    MTLRenderPassDescriptor *pass;
    id<MTLRenderCommandEncoder> encoder;
    if (!g_mtl_ready || g_mtl_failed || !g_view || !g_window ||
        !g_back.ctx || !g_mtl_layer) {
        return 0;
    }
    nui_rasterize_background(&g_back);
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
        g_mtl_background_hash_valid = 0;
    }
    BOOL uses_commands = g_back.background_signature_valid;
    background_hash = uses_commands ? g_back.rasterized_background.signature
                                    : nui_background_hash(&g_back, width, height, stride);
    if (!g_mtl_background_hash_valid ||
        uses_commands != nui_active_context().metalBackgroundUsesCommands ||
        background_hash != g_mtl_background_hash) {
        [g_mtl_texture replaceRegion:MTLRegionMake2D(0, 0, width, height)
                         mipmapLevel:0
                           withBytes:bytes
                         bytesPerRow:stride];
        g_mtl_background_hash = background_hash;
        g_mtl_background_hash_valid = 1;
        nui_active_context().metalBackgroundUsesCommands = uses_commands;
    }

#ifdef NAXUI_MACOS_TEST_CONTROL
    frame_text_signature = g_text_command_count ? g_queued_text_signature
                                                : 1469598103934665603ULL;
#endif
    glyph_status = nui_build_glyph_quads();
    if (glyph_status == 2) {
        nu_glyph_atlas_reset(g_glyph_atlas);
        glyph_status = nui_build_glyph_quads();
    }
    if (glyph_status != 1 || !nui_metal_upload_atlas() ||
        !nui_metal_upload_vertices(&g_mtl_glyph_buffer, g_glyph_vertices, g_glyph_vertex_count) ||
        !nui_metal_upload_vertices(&g_mtl_color_buffer, g_color_vertices, g_color_vertex_count)) {
        nui_flush_text_commands_software();
        return 0;
    }
    g_mtl_layer.contentsScale = g_pixel_scale;
    g_mtl_layer.frame = g_view.bounds;
    g_mtl_layer.drawableSize = CGSizeMake((CGFloat) width, (CGFloat) height);
    drawable = [g_mtl_layer nextDrawable];
    if (!drawable) {
        nui_metal_fail("drawable-unavailable");
        nui_flush_text_commands_software();
        return 0;
    }
    command_buffer = [g_mtl_queue commandBuffer];
    if (!command_buffer) {
        nui_metal_fail("no-command-buffer");
        nui_flush_text_commands_software();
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
        nui_flush_text_commands_software();
        return 0;
    }
    [encoder setRenderPipelineState:g_mtl_pipeline];
    [encoder setFragmentTexture:g_mtl_texture atIndex:0];
    [encoder drawPrimitives:MTLPrimitiveTypeTriangleStrip
                vertexStart:0
                vertexCount:4];
    if (!nui_metal_draw_glyph_quads(encoder, width, height)) {
        [encoder endEncoding];
        nui_flush_text_commands_software();
        return 0;
    }
    if (!nui_metal_draw_color_quads(encoder, width, height)) {
        [encoder endEncoding];
        nui_flush_text_commands_software();
        return 0;
    }
    [encoder endEncoding];
    frame_command_count = g_text_command_count;
    frame_quad_count = g_glyph_quad_count;
    frame_atlas_width = nu_glyph_atlas_width(g_glyph_atlas);
    frame_atlas_height = nu_glyph_atlas_height(g_glyph_atlas);
    frame_atlas_glyphs = nu_glyph_atlas_glyph_count(g_glyph_atlas);
    [command_buffer presentDrawable:drawable];
    [command_buffer commit];
    [command_buffer waitUntilCompleted];
    if (command_buffer.status == MTLCommandBufferStatusError) {
        nui_metal_fail(command_buffer.error.localizedDescription.UTF8String);
        nui_flush_text_commands_software();
        return 0;
    }
    nui_clear_text_commands();
#ifdef NAXUI_MACOS_TEST_CONTROL
    g_frame_text_signature = frame_text_signature;
#endif
    g_view.nuiImage = nil;
    g_metal_frames++;
    g_present_frames++;
    g_present_backend = NU_PRESENT_METAL;
    g_present_reason[0] = 0;
    if (g_metal_frames == 1) {
        printf("RENDER backend=metal first-frame=1 frames=%d drawable=%dx%d "
               "device=%s text=glyph-atlas+color-textures glyphs=%d "
               "quads=%d color-glyphs=%d color-quads=%d "
               "atlas=%dx%d atlas-glyphs=%d\n",
               g_metal_frames, (int) width, (int) height, g_mtl_device_name,
               frame_command_count, frame_quad_count, g_color_glyph_count,
               g_color_quad_count, frame_atlas_width, frame_atlas_height,
               frame_atlas_glyphs);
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

int nu_reduce_motion(void) {
#ifdef NAXUI_MACOS_TEST_CONTROL
    if (g_test_reduce_motion >= 0) return g_test_reduce_motion;
#endif
    @autoreleasepool {
        NSWorkspace *workspace = [NSWorkspace sharedWorkspace];
        return [workspace accessibilityDisplayShouldReduceMotion] ? 1 : 0;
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

#define NU_ATLAS_TEST_GLYPH_MAX 512

typedef struct {
    nu_glyph_atlas_entry_t entry;
    CGPoint position;
} nu_atlas_test_quad_t;

typedef struct {
    int width;
    int height;
    unsigned char value;
} nu_atlas_test_fill_t;

static int nui_atlas_test_fill(void *user, int scale, unsigned char **pixels,
                               int *width, int *height, float *quad_x,
                               float *quad_y, float *quad_width,
                               float *quad_height) {
    nu_atlas_test_fill_t *fill = (nu_atlas_test_fill_t *) user;
    size_t length;
    (void) scale;
    if (!fill || !pixels || !width || !height || !quad_x || !quad_y ||
        !quad_width || !quad_height || fill->width < 1 || fill->height < 1) {
        return 0;
    }
    length = (size_t) fill->width * (size_t) fill->height;
    *pixels = (unsigned char *) malloc(length);
    if (!*pixels) return 0;
    memset(*pixels, fill->value, length);
    *width = fill->width;
    *height = fill->height;
    *quad_x = 0;
    *quad_y = 0;
    *quad_width = (float) fill->width;
    *quad_height = (float) fill->height;
    return 1;
}

static int nui_atlas_test_collect(nu_glyph_atlas_t *atlas, const char *text,
                                  int size, int bold,
                                  nu_atlas_test_quad_t *quads, int capacity,
                                  int *quad_count, int *raster_count,
                                  CGFloat *line_ascent) {
    CTLineRef line;
    CFArrayRef runs;
    CGFloat ascent = 0;
    CFIndex run_index;
    if (!atlas || !text || !quad_count || !raster_count) return 0;
    line = nui_make_line(text, size, bold, 0, &ascent);
    if (!line) return 0;
    runs = CTLineGetGlyphRuns(line);
    for (run_index = 0; run_index < CFArrayGetCount(runs); run_index++) {
        CTRunRef run = (CTRunRef) CFArrayGetValueAtIndex(runs, run_index);
        CFIndex glyph_count = CTRunGetGlyphCount(run);
        CTFontRef run_font = (CTFontRef) CFDictionaryGetValue(
            (CFDictionaryRef) CTRunGetAttributes(run),
            kCTFontAttributeName);
        CFIndex offset;
        for (offset = 0; offset < glyph_count; offset += 128) {
            CGGlyph glyphs[128];
            CGPoint positions[128];
            CFIndex chunk = glyph_count - offset;
            CFIndex i;
            if (chunk > 128) chunk = 128;
            CTRunGetGlyphs(run, CFRangeMake(offset, chunk), glyphs);
            CTRunGetPositions(run, CFRangeMake(offset, chunk), positions);
            for (i = 0; i < chunk; i++) {
                CGRect bbox = nui_glyph_bbox(run_font, glyphs[i]);
                nu_glyph_request_t request;
                nu_glyph_atlas_entry_t entry;
                int before;
                if (bbox.size.width <= 0.01 || bbox.size.height <= 0.01)
                    continue;
                if (*quad_count >= capacity) {
                    CFRelease(line);
                    return 0;
                }
                request.font = run_font;
                request.glyph = glyphs[i];
                before = nu_glyph_atlas_glyph_count(atlas);
                if (!nu_glyph_atlas_ensure(
                        atlas,
                        nui_glyph_key(run_font, size, bold, glyphs[i]),
                        &request, nui_rasterize_glyph, &entry)) {
                    CFRelease(line);
                    return 0;
                }
                if (nu_glyph_atlas_glyph_count(atlas) > before)
                    (*raster_count)++;
                if (quads) {
                    quads[*quad_count].entry = entry;
                    quads[*quad_count].position = positions[i];
                }
                (*quad_count)++;
            }
        }
    }
    if (line_ascent) *line_ascent = ascent;
    CFRelease(line);
    return 1;
}

static void nui_atlas_test_composite(unsigned char *alpha, int width,
                                     int height, const unsigned char *coverage,
                                     int coverage_width, int coverage_height,
                                     int coverage_stride, int left, int top) {
    int row;
    if (!alpha || !coverage) return;
    for (row = 0; row < coverage_height; row++) {
        int x;
        int y = top + row;
        if (y < 0 || y >= height) continue;
        for (x = 0; x < coverage_width; x++) {
            int dx = left + x;
            unsigned char value;
            if (dx < 0 || dx >= width) continue;
            value = coverage[(size_t) row * (size_t) coverage_stride +
                             (size_t) x];
            if (value > alpha[(size_t) y * (size_t) width + (size_t) dx])
                alpha[(size_t) y * (size_t) width + (size_t) dx] = value;
        }
    }
}

static int nui_atlas_test_render_atlas(
    nu_glyph_atlas_t *atlas, const nu_atlas_test_quad_t *quads,
    int quad_count, float x, float y, CGFloat ascent, int scale,
    unsigned char *alpha, int width, int height) {
    int atlas_width = nu_glyph_atlas_width(atlas);
    const unsigned char *pixels = nu_glyph_atlas_pixels(atlas);
    int i;
    if (!atlas || !quads || !pixels || !alpha) return 0;
    memset(alpha, 0, (size_t) width * (size_t) height);
    for (i = 0; i < quad_count; i++) {
        const nu_glyph_atlas_entry_t *entry = &quads[i].entry;
        int left = (int) lroundf((x + quads[i].position.x) * scale +
                                 entry->quad_x);
        int top = (int) lroundf((y + ascent + quads[i].position.y) * scale +
                                entry->quad_y);
        nui_atlas_test_composite(
            alpha, width, height, pixels + (size_t) entry->y *
                                             (size_t) atlas_width +
                                     (size_t) entry->x,
            entry->width, entry->height, atlas_width, left, top);
    }
    return 1;
}

static int nui_atlas_test_render_old(const char *text, int size, int bold,
                                     float x, float y, int scale,
                                     unsigned char *alpha, int width,
                                     int height) {
    nu_surface_t surface;
    unsigned char *bytes;
    size_t stride;
    size_t length;
    int px;
    int py;
    memset(&surface, 0, sizeof(surface));
    if (!alpha || width < 1 || height < 1 ||
        !nui_surface_alloc(&surface, width / scale, height / scale, scale)) {
        return 0;
    }
    bytes = (unsigned char *) CGBitmapContextGetData(surface.ctx);
    stride = (size_t) CGBitmapContextGetBytesPerRow(surface.ctx);
    length = stride * (size_t) CGBitmapContextGetHeight(surface.ctx);
    if (!bytes) {
        nui_surface_free(&surface);
        return 0;
    }
    memset(bytes, 0, length);
    nui_draw_text_on_surface(&surface, (int) x, (int) y, text, size, bold, 0,
                             0xFFFFFF, 255,
                             nui_full_clip(&surface));
    memset(alpha, 0, (size_t) width * (size_t) height);
    for (py = 0; py < height; py++) {
        const unsigned char *row = bytes + (size_t) py * stride;
        for (px = 0; px < width; px++)
            alpha[(size_t) py * (size_t) width + (size_t) px] =
                row[(size_t) px * 4U + 3U];
    }
    nui_surface_free(&surface);
    return 1;
}

static int nui_atlas_test_neighbor(const unsigned char *mask, int width,
                                   int height, int x, int y) {
    int dy;
    for (dy = -1; dy <= 1; dy++) {
        int dx;
        int yy = y + dy;
        if (yy < 0 || yy >= height) continue;
        for (dx = -1; dx <= 1; dx++) {
            int xx = x + dx;
            if (xx < 0 || xx >= width) continue;
            if (mask[(size_t) yy * (size_t) width + (size_t) xx] >= 32)
                return 1;
        }
    }
    return 0;
}

static int nui_atlas_test_compare(const unsigned char *old_alpha,
                                  const unsigned char *atlas_alpha, int width,
                                  int height, int *old_pixels,
                                  int *atlas_pixels) {
    int old_count = 0;
    int atlas_count = 0;
    int old_matched = 0;
    int atlas_matched = 0;
    int y;
    for (y = 0; y < height; y++) {
        int x;
        for (x = 0; x < width; x++) {
            size_t at = (size_t) y * (size_t) width + (size_t) x;
            if (old_alpha[at] >= 32) {
                old_count++;
                if (nui_atlas_test_neighbor(atlas_alpha, width, height, x, y))
                    old_matched++;
            }
            if (atlas_alpha[at] >= 32) {
                atlas_count++;
                if (nui_atlas_test_neighbor(old_alpha, width, height, x, y))
                    atlas_matched++;
            }
        }
    }
    if (old_pixels) *old_pixels = old_count;
    if (atlas_pixels) *atlas_pixels = atlas_count;
    if (old_count < 1 || atlas_count < 1) return 0;
    if (old_matched * 100 < old_count * 90) return 0;
    if (atlas_matched * 100 < atlas_count * 90) return 0;
    return 1;
}

int nu_atlas_benchmark(int frames, int width, int height) {
    static const char *text = "NaxUI 你好 日本 atlas 123";
    nu_glyph_atlas_t *atlas;
    nu_atlas_test_quad_t quads[NU_ATLAS_TEST_GLYPH_MAX];
    int quad_count = 0;
    int raster_count = 0;
    int second_rasters = 0;
    int second_quads = 0;
    int dirty_x = 0;
    int dirty_y = 0;
    int dirty_width = 0;
    int dirty_height = 0;
    int second_dirty_width = 0;
    int second_dirty_height = 0;
    int atlas_dirty_bytes = 0;
    unsigned long long background_bytes;
    unsigned long long old_uploads;
    unsigned long long old_bytes;
    unsigned long long new_uploads;
    unsigned long long new_bytes;
    int reduction;
    int ok;
    if (frames < 2) frames = 2;
    if (width < 1) width = 480;
    if (height < 1) height = 620;
    atlas = nu_glyph_atlas_create(512, 512, 2048, 1);
    if (!atlas) return 0;
    nu_glyph_atlas_take_dirty(atlas, &dirty_x, &dirty_y, &dirty_width,
                              &dirty_height);
    ok = nui_atlas_test_collect(atlas, text, 18, 0, quads,
                                NU_ATLAS_TEST_GLYPH_MAX, &quad_count,
                                &raster_count, NULL);
    if (ok) {
        nu_glyph_atlas_take_dirty(atlas, &dirty_x, &dirty_y, &dirty_width,
                                  &dirty_height);
        ok = nui_atlas_test_collect(atlas, text, 18, 0, quads,
                                    NU_ATLAS_TEST_GLYPH_MAX, &second_quads,
                                    &second_rasters, NULL);
        nu_glyph_atlas_take_dirty(atlas, &dirty_x, &dirty_y,
                                  &second_dirty_width, &second_dirty_height);
    }
    atlas_dirty_bytes = dirty_width * dirty_height;
    background_bytes = (unsigned long long) width * (unsigned long long) height *
                       4ULL;
    old_uploads = (unsigned long long) frames;
    old_bytes = background_bytes * old_uploads;
    new_uploads = 2;
    new_bytes = background_bytes + (unsigned long long) atlas_dirty_bytes;
    reduction = old_bytes > 0
                    ? (int) ((old_bytes - new_bytes) * 100ULL / old_bytes)
                    : 0;
    ok = ok && quad_count > 0 && second_quads == quad_count &&
         second_rasters == 0 && second_dirty_width == 0 &&
         second_dirty_height == 0 && new_bytes < old_bytes;
    printf("GLYPH atlas-benchmark ok=%d text=\"%s\" frames=%d frame=%dx%d "
           "quads=%d unique-glyphs=%d rasters=%d second-rasters=%d "
           "old-texture-uploads=%llu old-upload-bytes=%llu "
           "atlas-texture-uploads=%llu atlas-upload-bytes=%llu "
           "saved-bytes=%llu reduction=%d%%\n",
           ok ? 1 : 0, text, frames, width, height, quad_count,
           nu_glyph_atlas_glyph_count(atlas), raster_count, second_rasters,
           old_uploads, old_bytes, new_uploads, new_bytes,
           old_bytes > new_bytes ? old_bytes - new_bytes : 0, reduction);
    fflush(stdout);
    nu_glyph_atlas_destroy(atlas);
    return ok ? 1 : 0;
}

int nu_atlas_selftest(const char *path) {
    static const char *text = "Atlas 日本 国 g A — 你好";
    const int test_width = 800;
    const int test_height = 120;
    const int test_size = 32;
    const int test_scale = 2;
    nu_glyph_atlas_t *atlas = NULL;
    nu_glyph_atlas_t *tiny = NULL;
    nu_atlas_test_quad_t quads[NU_ATLAS_TEST_GLYPH_MAX];
    unsigned char *old_alpha = NULL;
    unsigned char *atlas_alpha = NULL;
    unsigned char *old_rgba = NULL;
    unsigned char *atlas_rgba = NULL;
    int quad_count = 0;
    int second_quads = 0;
    int raster_count = 0;
    int second_rasters = 0;
    int old_pixels = 0;
    int atlas_pixels = 0;
    int overflow_glyphs = 0;
    int grew = 0;
    int dirty_x = 0;
    int dirty_y = 0;
    int dirty_width = 0;
    int dirty_height = 0;
    int occupancy = 0;
    CGFloat ascent = 0;
    char old_path[1024];
    int ok;
    @autoreleasepool {
        atlas = nu_glyph_atlas_create(512, 512, 2048, test_scale);
        if (!atlas) return 0;
        nu_glyph_atlas_take_dirty(atlas, &dirty_x, &dirty_y, &dirty_width,
                                  &dirty_height);
        ok = nui_atlas_test_collect(atlas, text, test_size, 0, quads,
                                    NU_ATLAS_TEST_GLYPH_MAX, &quad_count,
                                    &raster_count, &ascent);
        second_quads = 0;
        ok = ok && nui_atlas_test_collect(
                       atlas, text, test_size, 0, quads,
                       NU_ATLAS_TEST_GLYPH_MAX, &second_quads,
                       &second_rasters, &ascent);
        old_alpha = (unsigned char *) calloc(
            (size_t) test_width * (size_t) test_height, 1);
        atlas_alpha = (unsigned char *) calloc(
            (size_t) test_width * (size_t) test_height, 1);
        old_rgba = (unsigned char *) calloc(
            (size_t) test_width * (size_t) test_height * 4U, 1);
        atlas_rgba = (unsigned char *) calloc(
            (size_t) test_width * (size_t) test_height * 4U, 1);
        ok = ok && old_alpha && atlas_alpha && old_rgba && atlas_rgba;
        if (ok) {
            ok = nui_atlas_test_render_old(
                text, test_size, 0, 16, 12, test_scale, old_alpha,
                test_width, test_height);
            ok = ok && nui_atlas_test_render_atlas(
                           atlas, quads, quad_count, 16, 12, ascent,
                           test_scale, atlas_alpha, test_width,
                           test_height);
            ok = ok && nui_atlas_test_compare(
                           old_alpha, atlas_alpha, test_width, test_height,
                           &old_pixels, &atlas_pixels);
        }
        if (ok) {
            int y;
            for (y = 0; y < test_height; y++) {
                int x;
                for (x = 0; x < test_width; x++) {
                    size_t at = (size_t) y * (size_t) test_width + (size_t) x;
                    old_rgba[at * 4U] = old_alpha[at];
                    old_rgba[at * 4U + 1U] = old_alpha[at];
                    old_rgba[at * 4U + 2U] = old_alpha[at];
                    old_rgba[at * 4U + 3U] = 255;
                    atlas_rgba[at * 4U] = atlas_alpha[at];
                    atlas_rgba[at * 4U + 1U] = atlas_alpha[at];
                    atlas_rgba[at * 4U + 2U] = atlas_alpha[at];
                    atlas_rgba[at * 4U + 3U] = 255;
                }
            }
            if (path && path[0]) {
                ok = ok && nui_write_rgba_png(atlas_rgba, test_width,
                                              test_height, path);
                snprintf(old_path, sizeof(old_path), "%s.old.png", path);
                ok = ok && nui_write_rgba_png(old_rgba, test_width,
                                              test_height, old_path);
            }
        }

        tiny = nu_glyph_atlas_create(32, 32, 64, 1);
        if (!tiny) ok = 0;
        if (ok) {
            nu_atlas_test_fill_t fill = {13, 13, 220};
            nu_glyph_atlas_entry_t entry;
            int key = 0;
            while (key < 1024 &&
                   nu_glyph_atlas_ensure(tiny, 0x10000ULL + (uint64_t) key,
                                         &fill, nui_atlas_test_fill,
                                         &entry)) {
                key++;
            }
            overflow_glyphs = key;
            ok = key > 0 && key < 1024;
            grew = nu_glyph_atlas_grow(tiny);
            ok = ok && grew;
            ok = ok && nu_glyph_atlas_ensure(
                           tiny, 0x10000ULL + (uint64_t) key, &fill,
                           nui_atlas_test_fill, &entry);
            if (ok) {
                int second_fill = 0;
                while (second_fill < 1024 &&
                       nu_glyph_atlas_ensure(
                           tiny, 0x20000ULL + (uint64_t) second_fill, &fill,
                           nui_atlas_test_fill, &entry)) {
                    second_fill++;
                }
                ok = second_fill > 0 &&
                     nu_glyph_atlas_grow(tiny) == 0;
                nu_glyph_atlas_reset(tiny);
                ok = ok && nu_glyph_atlas_glyph_count(tiny) == 0 &&
                     nu_glyph_atlas_ensure(
                         tiny, 0x30000ULL, &fill, nui_atlas_test_fill,
                         &entry);
            }
        }
        occupancy = nu_glyph_atlas_used_pixels(atlas);
        ok = ok && quad_count > 0 && second_quads == quad_count &&
             raster_count == nu_glyph_atlas_glyph_count(atlas) &&
             second_rasters == 0 && occupancy > 0 &&
             nu_glyph_atlas_rebuild_count(atlas) == 0;
        printf("GLYPH atlas-selftest ok=%d text=\"%s\" quads=%d unique=%d "
               "rasters=%d second-rasters=%d occupancy=%d atlas=%dx%d "
               "old-pixels=%d atlas-pixels=%d overflow-glyphs=%d grew=%d "
               "rebuilds=%d png=%s\n",
               ok ? 1 : 0, text, quad_count,
               nu_glyph_atlas_glyph_count(atlas), raster_count,
               second_rasters, occupancy, nu_glyph_atlas_width(atlas),
               nu_glyph_atlas_height(atlas), old_pixels, atlas_pixels,
               overflow_glyphs, grew, nu_glyph_atlas_rebuild_count(atlas),
               path && path[0] ? path : "none");
        fflush(stdout);
        if (atlas) nu_glyph_atlas_destroy(atlas);
        if (tiny) nu_glyph_atlas_destroy(tiny);
        free(old_alpha);
        free(atlas_alpha);
        free(old_rgba);
        free(atlas_rgba);
    }
    return ok ? 1 : 0;
}

int nu_color_emoji_selftest(const char *path) {
    static const char *text = "Nax 😀 👨‍👩‍👧‍👦 done";
    static const char *fallback_text = "fallback \xEE\x80\x80";
    const int test_size = 32;
    const int test_scale = 2;
    int color_runs = 0;
    int color_glyphs = 0;
    int rasterized = 0;
    int color_pixels = 0;
    int non_gray_pixels = 0;
    int unique_colors = 0;
    int fallback_color_runs = 0;
    int fallback_glyphs = 0;
    int ok = 1;
    unsigned char seen[4096];
    char png_path[1024];
    @autoreleasepool {
        CTLineRef line;
        CTLineRef fallback_line;
        CFArrayRef runs;
        CGFloat ascent = 0;
        CFIndex run_index;
        memset(seen, 0, sizeof(seen));
        line = nui_make_line(text, test_size, 0, 0, &ascent);
        if (!line) {
            ok = 0;
        } else {
            runs = CTLineGetGlyphRuns(line);
            for (run_index = 0; run_index < CFArrayGetCount(runs); run_index++) {
                CTRunRef run =
                    (CTRunRef) CFArrayGetValueAtIndex(runs, run_index);
                CTFontRef run_font = (CTFontRef) CFDictionaryGetValue(
                    (CFDictionaryRef) CTRunGetAttributes(run),
                    kCTFontAttributeName);
                CFIndex glyph_count = CTRunGetGlyphCount(run);
                int is_color =
                    run_font &&
                    (CTFontGetSymbolicTraits(run_font) &
                     kCTFontTraitColorGlyphs) != 0;
                CFIndex i;
                if (is_color) color_runs++;
                for (i = 0; i < glyph_count; i++) {
                    CGGlyph glyph;
                    CGRect bbox;
                    if (!is_color) continue;
                    CTRunGetGlyphs(run, CFRangeMake(i, 1), &glyph);
                    bbox = nui_glyph_bbox(run_font, glyph);
                    if (bbox.size.width <= 0.01 || bbox.size.height <= 0.01)
                        continue;
                    color_glyphs++;
                    {
                        nu_color_glyph_request_t request;
                        unsigned char *pixels = NULL;
                        int width = 0;
                        int height = 0;
                        float quad_x = 0;
                        float quad_y = 0;
                        float quad_width = 0;
                        float quad_height = 0;
                        int y;
                        request.font = run_font;
                        request.glyph = glyph;
                        if (!nui_rasterize_color_glyph(
                                &request, test_scale, &pixels, &width, &height,
                                &quad_x, &quad_y, &quad_width,
                                &quad_height)) {
                            ok = 0;
                            continue;
                        }
                        rasterized++;
                        for (y = 0; y < height; y++) {
                            int x;
                            for (x = 0; x < width; x++) {
                                const unsigned char *pixel =
                                    pixels +
                                    ((size_t) y * (size_t) width +
                                     (size_t) x) *
                                        4U;
                                int alpha = pixel[3];
                                int r = pixel[0];
                                int g = pixel[1];
                                int b = pixel[2];
                                int high = r;
                                int low = r;
                                int key;
                                if (g > high) high = g;
                                if (b > high) high = b;
                                if (g < low) low = g;
                                if (b < low) low = b;
                                if (alpha <= 32) continue;
                                color_pixels++;
                                if (high - low > 8) non_gray_pixels++;
                                key = ((r >> 4) << 8) | ((g >> 4) << 4) |
                                      (b >> 4);
                                if (seen[key] == 0) {
                                    seen[key] = 1;
                                    unique_colors++;
                                }
                            }
                        }
                        free(pixels);
                    }
                }
            }
            CFRelease(line);
        }

        fallback_line = nui_make_line(fallback_text, test_size, 0, 0, NULL);
        if (!fallback_line) {
            ok = 0;
        } else {
            runs = CTLineGetGlyphRuns(fallback_line);
            for (run_index = 0; run_index < CFArrayGetCount(runs); run_index++) {
                CTRunRef run =
                    (CTRunRef) CFArrayGetValueAtIndex(runs, run_index);
                CTFontRef run_font = (CTFontRef) CFDictionaryGetValue(
                    (CFDictionaryRef) CTRunGetAttributes(run),
                    kCTFontAttributeName);
                CFIndex glyph_count = CTRunGetGlyphCount(run);
                int is_color =
                    run_font &&
                    (CTFontGetSymbolicTraits(run_font) &
                     kCTFontTraitColorGlyphs) != 0;
                CFIndex i;
                if (is_color) fallback_color_runs++;
                for (i = 0; i < glyph_count; i++) {
                    CGGlyph glyph;
                    CGRect bbox;
                    CTRunGetGlyphs(run, CFRangeMake(i, 1), &glyph);
                    bbox = nui_glyph_bbox(run_font, glyph);
                    if (bbox.size.width > 0.01 && bbox.size.height > 0.01)
                        fallback_glyphs++;
                }
            }
            CFRelease(fallback_line);
        }
        ok = ok && color_runs >= 2 && color_glyphs >= 2 &&
             rasterized == color_glyphs && color_pixels > 100 &&
             non_gray_pixels > 50 && unique_colors >= 2 &&
             fallback_color_runs == 0 && fallback_glyphs > 0;

        if (ok && path && path[0]) {
            nu_surface_t surface;
            memset(&surface, 0, sizeof(surface));
            if (!nui_surface_alloc(&surface, 800, 160, 1)) {
                ok = 0;
            } else {
                CGContextSetRGBFillColor(surface.ctx, 1, 1, 1, 1);
                CGContextFillRect(surface.ctx,
                                  CGRectMake(0, 0, 800, 160));
                nui_draw_text_on_surface(
                    &surface, 24, 20, text, test_size, 0, 0, 0x202020, 255,
                    nui_full_clip(&surface));
                nui_draw_text_on_surface(
                    &surface, 24, 78, fallback_text, 20, 0, 0, 0x606060, 255,
                    nui_full_clip(&surface));
                nui_draw_text_on_surface(
                    &surface, 24, 126, "fallback is monochrome or tofu",
                    14, 0, 0, 0x606060, 255, nui_full_clip(&surface));
                if (!nui_write_png(surface.ctx, path)) ok = 0;
                nui_surface_free(&surface);
            }
        }
    }
    snprintf(png_path, sizeof(png_path), "%s",
             path && path[0] ? path : "none");
    printf("COLOR emoji-selftest ok=%d text=\"%s\" color-runs=%d "
           "color-glyphs=%d rasterized=%d color-pixels=%d "
           "non-gray-pixels=%d unique-colors=%d fallback-color-runs=%d "
           "fallback-glyphs=%d png=%s\n",
           ok ? 1 : 0, text, color_runs, color_glyphs, rasterized,
           color_pixels, non_gray_pixels, unique_colors, fallback_color_runs,
           fallback_glyphs, png_path);
    fflush(stdout);
    return ok ? 1 : 0;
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
    if ([role isEqualToString:@"textarea"]) return NSAccessibilityTextAreaRole;
    if ([role isEqualToString:@"checkbox"]) return NSAccessibilityCheckBoxRole;
    if ([role isEqualToString:@"radio"]) return NSAccessibilityRadioButtonRole;
    if ([role isEqualToString:@"radiogroup"]) return NSAccessibilityRadioGroupRole;
    if ([role isEqualToString:@"switch"]) return NSAccessibilityCheckBoxRole;
    if ([role isEqualToString:@"slider"]) return NSAccessibilitySliderRole;
    if ([role isEqualToString:@"combobox"]) return NSAccessibilityComboBoxRole;
    if ([role isEqualToString:@"menu"]) return NSAccessibilityMenuRole;
    if ([role isEqualToString:@"menuitem"]) return NSAccessibilityMenuItemRole;
    if ([role isEqualToString:@"tablist"]) return NSAccessibilityTabGroupRole;
    if ([role isEqualToString:@"tab"]) return NSAccessibilityRadioButtonRole;
    if ([role isEqualToString:@"table"]) return NSAccessibilityTableRole;
    if ([role isEqualToString:@"row"]) return NSAccessibilityRowRole;
    if ([role isEqualToString:@"cell"]) return NSAccessibilityCellRole;
    if ([role isEqualToString:@"tree"]) return NSAccessibilityOutlineRole;
    if ([role isEqualToString:@"treeitem"]) return NSAccessibilityRowRole;
    if ([role isEqualToString:@"progressbar"])
        return NSAccessibilityProgressIndicatorRole;
    if ([role isEqualToString:@"grid"]) return NSAccessibilityGridRole;
    if ([role isEqualToString:@"list"]) return NSAccessibilityListRole;
    if ([role isEqualToString:@"listitem"]) return NSAccessibilityRowRole;
    if ([role isEqualToString:@"heading"]) return @"AXHeading";
    if ([role isEqualToString:@"alert"]) return NSAccessibilityStaticTextRole;
    if ([role isEqualToString:@"status"]) return NSAccessibilityStaticTextRole;
    if ([role isEqualToString:@"text"]) return NSAccessibilityStaticTextRole;
    if ([role isEqualToString:@"img"]) return NSAccessibilityImageRole;
    if ([role isEqualToString:@"dialog"]) return NSAccessibilityGroupRole;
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

static NSRect nui_a11y_node_rect(NSDictionary *node) {
    NSNumber *x;
    NSNumber *y;
    NSNumber *width;
    NSNumber *height;
    x = [node[@"x"] isKindOfClass:[NSNumber class]] ? node[@"x"] : nil;
    y = [node[@"y"] isKindOfClass:[NSNumber class]] ? node[@"y"] : nil;
    width = [node[@"w"] isKindOfClass:[NSNumber class]] ? node[@"w"] : nil;
    height = [node[@"h"] isKindOfClass:[NSNumber class]] ? node[@"h"] : nil;
    if (!width || !height || width.doubleValue <= 0 || height.doubleValue <= 0) {
        return NSMakeRect(0, 0, 0, 0);
    }
    return NSMakeRect(x ? x.doubleValue : 0, y ? y.doubleValue : 0,
                      MAX(width.doubleValue, 1), MAX(height.doubleValue, 1));
}

static NSRect nui_a11y_json_frame(NSDictionary *node, NSRect fallback) {
    NSNumber *x = [node[@"x"] isKindOfClass:[NSNumber class]] ? node[@"x"] : nil;
    NSNumber *y = [node[@"y"] isKindOfClass:[NSNumber class]] ? node[@"y"] : nil;
    NSNumber *w = [node[@"w"] isKindOfClass:[NSNumber class]] ? node[@"w"] : nil;
    NSNumber *h = [node[@"h"] isKindOfClass:[NSNumber class]] ? node[@"h"] : nil;
    if (!x || !y || !w || !h) return fallback;
    return NSMakeRect(x.doubleValue, y.doubleValue,
                      MAX(w.doubleValue, 0), MAX(h.doubleValue, 0));
}

static NSRect nui_a11y_screen_rect(NSView *view, NSRect local) {
    NSRect window_rect;
    if (!view || !view.window) return local;
    window_rect = [view convertRect:local toView:nil];
    return [view.window convertRectToScreen:window_rect];
}

static void nui_a11y_collect_live_nodes(NSArray *elements,
                                        NSMutableArray *live_nodes) {
    NSUInteger i;
    for (i = 0; i < elements.count; i++) {
        id child = elements[i];
        id<NSAccessibility> element;
        if (![child conformsToProtocol:@protocol(NSAccessibility)]) continue;
        element = child;
        if ([child isKindOfClass:[NaxA11yElement class]] &&
            ((NaxA11yElement *) child).naxLiveRegion) {
            NSString *path = [element accessibilityIdentifier];
            if (path.length > 0) {
                [live_nodes addObject:@{
                    @"path" : path,
                    @"element" : child,
                }];
            }
        }
        {
            NSArray *nested = [element accessibilityChildren];
            nui_a11y_collect_live_nodes(nested ? nested : @[], live_nodes);
        }
    }
}

static NSString *nui_a11y_live_node_text(NSDictionary *node) {
    id element = node[@"element"];
    NSString *label;
    id value;
    if (![element isKindOfClass:[NaxA11yElement class]]) return nil;
    label = [(NaxA11yElement *) element accessibilityLabel];
    value = [(NaxA11yElement *) element accessibilityValue];
    if (label.length > 0) return label;
    if ([value isKindOfClass:[NSString class]] &&
        [(NSString *) value length] > 0) {
        return (NSString *) value;
    }
    return nil;
}

static void nui_a11y_announce_new_live_nodes(NSArray *previous,
                                             NSArray *current) {
    NSMutableSet *previous_paths = [NSMutableSet set];
    NSUInteger i;
    for (i = 0; i < previous.count; i++) {
        NSDictionary *node = [previous[i] isKindOfClass:[NSDictionary class]]
                                 ? previous[i]
                                 : nil;
        NSString *path = [node[@"path"] isKindOfClass:[NSString class]]
                             ? node[@"path"]
                             : nil;
        if (path.length > 0) [previous_paths addObject:path];
    }
    for (i = 0; i < current.count; i++) {
        NSDictionary *node = [current[i] isKindOfClass:[NSDictionary class]]
                                 ? current[i]
                                 : nil;
        NSString *path = [node[@"path"] isKindOfClass:[NSString class]]
                             ? node[@"path"]
                             : nil;
        NSString *text;
        if (path.length == 0 || [previous_paths containsObject:path]) continue;
        text = nui_a11y_live_node_text(node);
        if (text.length == 0) continue;
#ifdef NAXUI_MACOS_TEST_CONTROL
        printf("SMOKE announcement text=%s\n", text.UTF8String);
        fflush(stdout);
#endif
        NSAccessibilityPostNotificationWithUserInfo(
            NSApp, NSAccessibilityAnnouncementRequestedNotification,
            @{
                NSAccessibilityAnnouncementKey : text,
                NSAccessibilityPriorityKey :
                    @(NSAccessibilityPriorityMedium),
            });
    }
}

static NSUInteger nui_utf16_length_for_utf8_bytes(NSString *value, int bytes);

static BOOL nui_a11y_label_matches_role(NSString *label, NSString *role) {
    if (label.length == 0) return YES;
    if ([label isEqualToString:role]) return YES;
    if ([role isEqualToString:@"group"] && [label isEqualToString:@"group"])
        return YES;
    return NO;
}

static NSAccessibilityElement *nui_a11y_build_node(
    NSDictionary *node, NSView *view, NSRect local_frame, NSRect parent_frame,
    id parent) {
    NSString *role;
    NSString *label;
    NSString *hint;
    NSString *path;
    NSString *value;
    NaxA11yElement *element;
    NSArray *children;
    NSMutableArray *built;
    NSNumber *checked;
    NSNumber *expanded;
    NSNumber *selected;
    NSNumber *enabled;
    NSNumber *minimum;
    NSNumber *maximum;
    NSNumber *selection_start;
    NSNumber *selection_end;
    NSNumber *focused;
    id expanded_relevant;
    id live_region;
    NSUInteger i;
    NSRect parent_space;
    NaxUIWindowContext *ctx = nui_active_context();

    role = [node[@"role"] isKindOfClass:[NSString class]] ? node[@"role"] : @"group";
    if ([role isEqualToString:@"textbox"] && [node[@"multiline"] boolValue]) {
        role = @"textarea";
    }
    label = [node[@"label"] isKindOfClass:[NSString class]] ? node[@"label"] : @"";
    if (nui_a11y_label_matches_role(label, role)) label = @"";
    hint = [node[@"hint"] isKindOfClass:[NSString class]] ? node[@"hint"] : nil;
    path = [node[@"path"] isKindOfClass:[NSString class]] ? node[@"path"] : @"";
    value = [node[@"value"] isKindOfClass:[NSString class]] ? node[@"value"] : nil;
    if (!value &&
        ([role isEqualToString:@"textbox"] || [role isEqualToString:@"progressbar"])) {
        value = label;
    }
    checked = [node[@"checked"] isKindOfClass:[NSNumber class]] ? node[@"checked"] : nil;
    expanded = [node[@"expanded"] isKindOfClass:[NSNumber class]] ? node[@"expanded"] : nil;
    selected = [node[@"selected"] isKindOfClass:[NSNumber class]] ? node[@"selected"] : nil;
    enabled = [node[@"enabled"] isKindOfClass:[NSNumber class]] ? node[@"enabled"] : nil;
    minimum = [node[@"min"] isKindOfClass:[NSNumber class]] ? node[@"min"] : nil;
    maximum = [node[@"max"] isKindOfClass:[NSNumber class]] ? node[@"max"] : nil;
    selection_start = [node[@"selectionStart"] isKindOfClass:[NSNumber class]]
                          ? node[@"selectionStart"]
                          : nil;
    selection_end = [node[@"selectionEnd"] isKindOfClass:[NSNumber class]]
                        ? node[@"selectionEnd"]
                        : nil;
    focused = [node[@"focused"] isKindOfClass:[NSNumber class]]
                  ? node[@"focused"]
                  : nil;
    expanded_relevant = node[@"expandedRelevant"];
    live_region = node[@"liveRegion"];

    element = [NaxA11yElement
        accessibilityElementWithRole:nui_a11y_role_for(role)
                               frame:local_frame
                               label:label
                              parent:parent];
    if (!element) return nil;
    element.naxExpandedRelevant = [expanded_relevant respondsToSelector:
                                      @selector(boolValue)]
                                      ? [expanded_relevant boolValue]
                                      : ([role isEqualToString:@"treeitem"] ||
                                         [role isEqualToString:@"combobox"] ||
                                         [role isEqualToString:@"dialog"]);
    element.naxLiveRegion = [live_region respondsToSelector:@selector(boolValue)]
                                ? [live_region boolValue]
                                : NO;
    element.naxSelectedRelevant =
        [role isEqualToString:@"radio"] ||
        [role isEqualToString:@"tab"] ||
        [role isEqualToString:@"row"] ||
        [role isEqualToString:@"listitem"] ||
        [role isEqualToString:@"menuitem"] ||
        [role isEqualToString:@"treeitem"] ||
        [role isEqualToString:@"cell"];
    element.naxValueRelevant =
        [role isEqualToString:@"textbox"] ||
        [role isEqualToString:@"textarea"] ||
        [role isEqualToString:@"checkbox"] ||
        [role isEqualToString:@"radio"] ||
        [role isEqualToString:@"switch"] ||
        [role isEqualToString:@"tab"] ||
        [role isEqualToString:@"slider"] ||
        [role isEqualToString:@"progressbar"] ||
        [role isEqualToString:@"combobox"];
    element.naxRangeRelevant =
        [role isEqualToString:@"slider"] ||
        [role isEqualToString:@"progressbar"];
    element.naxPlaceholderRelevant =
        [role isEqualToString:@"textbox"] ||
        [role isEqualToString:@"textarea"];
    element.naxSelectionRelevant = element.naxPlaceholderRelevant;
    parent_space = local_frame;
    if (parent_frame.size.width > 0 || parent_frame.size.height > 0) {
        parent_space = NSMakeRect(
            local_frame.origin.x - parent_frame.origin.x,
            local_frame.origin.y - parent_frame.origin.y,
            local_frame.size.width, local_frame.size.height);
    }
    element.accessibilityFrameInParentSpace = parent_space;
    element.accessibilityFrame = nui_a11y_screen_rect(view, local_frame);
    element.accessibilityWindow = view.window;
    element.accessibilityTopLevelUIElement = view.window;
    element.accessibilityActivationPoint =
        NSMakePoint(NSMidX(element.accessibilityFrame),
                    NSMidY(element.accessibilityFrame));
    if (hint.length > 0) element.accessibilityHelp = hint;
    if (label.length > 0 &&
        ([role isEqualToString:@"menuitem"] ||
         [role isEqualToString:@"tree"])) {
        element.accessibilityTitle = label;
    }
    if (element.naxValueRelevant && value != nil) {
        element.accessibilityValue = value;
    }
    if (([role isEqualToString:@"textbox"] ||
         [role isEqualToString:@"textarea"]) &&
        label.length > 0) {
        element.accessibilityPlaceholderValue = label;
    }
    if (path.length > 0) element.accessibilityIdentifier = path;
    if (([role isEqualToString:@"textbox"] ||
         [role isEqualToString:@"textarea"]) &&
        selection_start && selection_end) {
        NSUInteger start = nui_utf16_length_for_utf8_bytes(
            value ? value : @"", selection_start.intValue);
        NSUInteger end = nui_utf16_length_for_utf8_bytes(
            value ? value : @"", selection_end.intValue);
        if (start > end) {
            NSUInteger swap = start;
            start = end;
            end = swap;
        }
        element.accessibilitySelectedTextRange = NSMakeRange(start, end - start);
    }
    element.accessibilityEnabled = enabled ? enabled.boolValue : YES;
    if (selected && element.naxSelectedRelevant) {
        element.accessibilitySelected = selected.boolValue;
    }
    if (expanded && element.naxExpandedRelevant) {
        element.accessibilityExpanded = expanded.boolValue;
    }
    if ([role isEqualToString:@"switch"])
        element.accessibilitySubrole = NSAccessibilitySwitchSubrole;
    if ([role isEqualToString:@"dialog"])
        element.accessibilitySubrole = NSAccessibilityDialogSubrole;
    if (checked && ([role isEqualToString:@"checkbox"] ||
                    [role isEqualToString:@"radio"] ||
                    [role isEqualToString:@"switch"] ||
                    [role isEqualToString:@"tab"])) {
        element.accessibilityValue = checked;
        if ([role isEqualToString:@"radio"] ||
            [role isEqualToString:@"tab"]) {
            element.accessibilitySelected = checked.boolValue;
        }
    }
    if ([role isEqualToString:@"slider"] && value.length > 0) {
        element.accessibilityValue = @([value intValue]);
    }
    if ([role isEqualToString:@"slider"] ||
        [role isEqualToString:@"progressbar"]) {
        if (minimum) element.accessibilityMinValue = minimum;
        if (maximum) element.accessibilityMaxValue = maximum;
    }
    if (focused && focused.boolValue) {
        element.accessibilityFocused = YES;
        ctx.a11yFocusedElement = element;
        ctx.a11yFocusPath = [path copy];
        ctx.a11yFocusEditable = [role isEqualToString:@"textbox"] ||
                                [role isEqualToString:@"textarea"];
    }

    children = [node[@"children"] isKindOfClass:[NSArray class]] ? node[@"children"] : @[];
    built = [NSMutableArray arrayWithCapacity:children.count];
    for (i = 0; i < children.count; i++) {
        NSDictionary *child_node = [children[i] isKindOfClass:[NSDictionary class]]
                                       ? children[i]
                                       : nil;
        NSRect child_frame;
        NSAccessibilityElement *child;
        if (!child_node) continue;
        child_frame = nui_a11y_json_frame(
            child_node, nui_a11y_slice(local_frame, i, children.count));
        child = nui_a11y_build_node(child_node, view, child_frame, local_frame,
                                    element);
        if (!child) continue;
        [element accessibilityAddChildElement:child];
        [built addObject:child];
    }
    return element;
}

static NSUInteger nui_a11y_layout_node_hash(NSDictionary *node) {
    NSUInteger hash = 2166136261u;
    NSString *path;
    NSString *role;
    NSArray *children;
    NSNumber *x;
    NSNumber *y;
    NSNumber *width;
    NSNumber *height;
    NSNumber *focused;
    NSUInteger i;
    path = [node[@"path"] isKindOfClass:[NSString class]] ? node[@"path"] : @"";
    role = [node[@"role"] isKindOfClass:[NSString class]] ? node[@"role"] : @"";
    children = [node[@"children"] isKindOfClass:[NSArray class]]
                   ? node[@"children"]
                   : @[];
    x = [node[@"x"] isKindOfClass:[NSNumber class]] ? node[@"x"] : nil;
    y = [node[@"y"] isKindOfClass:[NSNumber class]] ? node[@"y"] : nil;
    width = [node[@"w"] isKindOfClass:[NSNumber class]] ? node[@"w"] : nil;
    height = [node[@"h"] isKindOfClass:[NSNumber class]] ? node[@"h"] : nil;
    focused = [node[@"focused"] isKindOfClass:[NSNumber class]]
                  ? node[@"focused"]
                  : nil;
    hash = (hash ^ path.hash) * 16777619u;
    hash = (hash ^ role.hash) * 16777619u;
    hash = (hash ^ children.count) * 16777619u;
    hash = (hash ^ (NSUInteger)(x.doubleValue * 16.0)) * 16777619u;
    hash = (hash ^ (NSUInteger)(y.doubleValue * 16.0)) * 16777619u;
    hash = (hash ^ (NSUInteger)(width.doubleValue * 16.0)) * 16777619u;
    hash = (hash ^ (NSUInteger)(height.doubleValue * 16.0)) * 16777619u;
    hash = (hash ^ (NSUInteger)focused.boolValue) * 16777619u;
    for (i = 0; i < children.count; i++) {
        NSDictionary *child =
            [children[i] isKindOfClass:[NSDictionary class]] ? children[i] : nil;
        if (!child) continue;
        hash = (hash ^ nui_a11y_layout_node_hash(child)) * 16777619u;
    }
    return hash;
}

static BOOL nui_a11y_rebuild(BOOL *layout_changed) {
    NSString *json;
    NSData *data;
    NSError *error = nil;
    id object;
    NSDictionary *root;
    NSArray *children;
    NSMutableArray *built;
    NSRect frame;
    NSUInteger i;
    NSString *previous_focus;
    NSMutableArray *live_nodes;
    NSArray *previous_live_nodes;
    NaxUIWindowContext *ctx = nui_active_context();
    NSUInteger previous_layout = g_a11y_layout_hash;
    NSUInteger layout_hash;

    if (layout_changed) *layout_changed = NO;
    previous_focus = ctx.a11yFocusPath ? [ctx.a11yFocusPath copy] : nil;
    previous_live_nodes = ctx.a11yLiveNodes
                              ? [ctx.a11yLiveNodes copy]
                              : [NSArray array];
    g_a11y_children = nil;
    g_a11y_root_label = nil;
    g_a11y_root_hint = nil;
    live_nodes = [NSMutableArray array];
    ctx.a11yLiveNodes = @[];
    ctx.a11yFocusedElement = nil;
    ctx.a11yFocusPath = nil;
    ctx.a11yFocusEditable = NO;
    if (!ctx->a11y_json || !ctx->a11y_json[0]) {
        g_a11y_layout_hash = 0;
        nui_a11y_announce_new_live_nodes(previous_live_nodes, @[]);
        if (layout_changed && previous_layout != 0) *layout_changed = YES;
        return NO;
    }
    json = [NSString stringWithUTF8String:g_a11y_json];
    if (!json) {
        fprintf(stderr, "[NaxUI] a11y JSON is not valid UTF-8\n");
        g_a11y_layout_hash = 0;
        nui_a11y_announce_new_live_nodes(previous_live_nodes, @[]);
        if (layout_changed && previous_layout != 0) *layout_changed = YES;
        return NO;
    }
    data = [json dataUsingEncoding:NSUTF8StringEncoding];
    object = [NSJSONSerialization JSONObjectWithData:data options:0 error:&error];
    if (![object isKindOfClass:[NSDictionary class]]) {
        fprintf(stderr, "[NaxUI] a11y JSON parse failed: %s\n",
                error ? error.localizedDescription.UTF8String : "not-an-object");
        g_a11y_layout_hash = 0;
        nui_a11y_announce_new_live_nodes(previous_live_nodes, @[]);
        if (layout_changed && previous_layout != 0) *layout_changed = YES;
        return NO;
    }
    root = (NSDictionary *) object;
    layout_hash = nui_a11y_layout_node_hash(root);
    if (layout_changed) *layout_changed = previous_layout != layout_hash;
    g_a11y_layout_hash = layout_hash;
    g_a11y_root_label = [root[@"label"] isKindOfClass:[NSString class]]
                            ? root[@"label"]
                            : @"NaxUI";
    if (g_a11y_root_label.length == 0 ||
        [g_a11y_root_label isEqualToString:@"group"]) {
        NSString *title = g_view.window.title;
        g_a11y_root_label = title.length > 0 ? title : @"NaxUI";
    }
    g_a11y_root_hint =
        [root[@"hint"] isKindOfClass:[NSString class]] ? root[@"hint"] : nil;

    frame = g_view ? g_view.bounds : NSMakeRect(0, 0, 480, 620);
    if (nui_a11y_node_rect(root).size.width > 0) {
        frame = nui_a11y_node_rect(root);
    }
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
                                    nui_a11y_json_frame(
                                        child_node,
                                        nui_a11y_slice(frame, i, children.count)),
                                    frame, g_view);
        if (child) [built addObject:child];
    }
    g_a11y_children = [built copy];
    nui_a11y_collect_live_nodes(built, live_nodes);
    ctx.a11yLiveNodes = [live_nodes copy];
    nui_a11y_announce_new_live_nodes(previous_live_nodes, ctx.a11yLiveNodes);
    return ![previous_focus isEqualToString:ctx.a11yFocusPath];
}

static void nui_publish_frame(void) {
    CGImageRef image;
    NSImage *ns_image;
    NSDictionary *hints;
    if (!g_view || !g_back.ctx) return;
    if (g_mtl_ready && !g_mtl_failed) {
        if (nui_metal_present()) return;
        nui_flush_text_commands_software();
    }
    nui_rasterize_background(&g_back);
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

- (void)updateTrackingAreas {
    NSTrackingAreaOptions options;
    NSTrackingArea *area;
    [super updateTrackingAreas];
    if (self.nuiTrackingArea) {
        [self removeTrackingArea:self.nuiTrackingArea];
        self.nuiTrackingArea = nil;
    }
    options = NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited |
              NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect;
    area = [[NSTrackingArea alloc] initWithRect:NSZeroRect
                                        options:options
                                          owner:self
                                       userInfo:nil];
    if (!area) return;
    self.nuiTrackingArea = area;
    [self addTrackingArea:area];
}

- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    if (self.window) {
        [self.window setAcceptsMouseMovedEvents:YES];
        [self updateTrackingAreas];
    }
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
    int window_id = nui_window_id_for_view(self);
    if (window_id < 0) return @"NaxUI";
    NaxUIWindowContext *ctx = g_windows[window_id];
    return ctx.a11yRootLabel ?: @"NaxUI";
}

- (NSString *)accessibilityHelp {
    int window_id = nui_window_id_for_view(self);
    if (window_id < 0) return nil;
    NaxUIWindowContext *ctx = g_windows[window_id];
    return ctx.a11yRootHint;
}

- (NSArray *)accessibilityChildren {
    int window_id = nui_window_id_for_view(self);
    if (window_id < 0) return @[];
    NaxUIWindowContext *ctx = g_windows[window_id];
    return ctx.a11yChildren ?: @[];
}

- (id)accessibilityFocusedUIElement {
    int window_id = nui_window_id_for_view(self);
    if (window_id >= 0) nu_select_window(window_id);
    return nui_active_context().a11yFocusedElement;
}

- (BOOL)becomeFirstResponder {
    if (self.inputContext) [self.inputContext activate];
    return YES;
}

- (BOOL)resignFirstResponder {
    int window_id = nui_window_id_for_view(self);
    if (window_id >= 0) nu_select_window(window_id);
    if (self.inputContext) [self.inputContext deactivate];
    nui_clear_preedit();
    return [super resignFirstResponder];
}

- (void)drawRect:(NSRect)dirty_rect {
    int window_id = nui_window_id_for_view(self);
    (void) dirty_rect;
    if (window_id >= 0) nu_select_window(window_id);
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
    int window_id = nui_window_id_for_view(self);
    nu_select_window(window_id);
    NSUInteger flags = event.modifierFlags;
    int shift = (flags & NSEventModifierFlagShift) ? 1 : 0;
    int ctrl = (flags & NSEventModifierFlagControl) ? 1 : 0;
    int alt = (flags & NSEventModifierFlagOption) ? 1 : 0;
    int meta = (flags & NSEventModifierFlagCommand) ? 1 : 0;
    [self.window makeFirstResponder:self];
    point = [self convertPoint:event.locationInWindow fromView:nil];
    nui_event_push_click(window_id, (int) floor(point.x), (int) floor(point.y),
                         shift, ctrl, alt, meta);
}

- (void)mouseMoved:(NSEvent *)event {
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    nui_event_push_pointer_move(
        nui_window_id_for_view(self),
        (int) floor(point.x),
        (int) floor(point.y)
    );
}

- (void)mouseEntered:(NSEvent *)event {
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    nui_event_push_pointer_move(
        nui_window_id_for_view(self),
        (int) floor(point.x),
        (int) floor(point.y)
    );
}

- (void)mouseExited:(NSEvent *)event {
    (void) event;
    nui_event_push_pointer_leave(nui_window_id_for_view(self));
}

- (void)mouseDragged:(NSEvent *)event {
    NSPoint point;
    int window_id = nui_window_id_for_view(self);
    nu_select_window(window_id);
    NSUInteger flags = event.modifierFlags;
    int shift = (flags & NSEventModifierFlagShift) ? 1 : 0;
    int ctrl = (flags & NSEventModifierFlagControl) ? 1 : 0;
    int alt = (flags & NSEventModifierFlagOption) ? 1 : 0;
    int meta = (flags & NSEventModifierFlagCommand) ? 1 : 0;
    point = [self convertPoint:event.locationInWindow fromView:nil];
    nui_event_push_drag(window_id, (int) floor(point.x), (int) floor(point.y),
                        shift, ctrl, alt, meta);
}

- (void)mouseUp:(NSEvent *)event {
    (void) event;
    nui_event_push_drag_end(nui_window_id_for_view(self));
}

- (void)rightMouseDown:(NSEvent *)event {
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    nu_select_window(nui_window_id_for_view(self));
    (void) nui_desktop_show_context_menu(point);
}

- (void)copy:(id)sender {
    (void) sender;
    nui_event_push_key_ex(nui_window_id_for_view(self), 3, 1020, 0, 0, 0, 1, 0);
}

- (void)cut:(id)sender {
    (void) sender;
    nui_event_push_key_ex(nui_window_id_for_view(self), 3, 1021, 0, 0, 0, 1, 0);
}

- (void)paste:(id)sender {
    (void) sender;
    nui_event_push_key_ex(nui_window_id_for_view(self), 3, 1022, 0, 0, 0, 1, 0);
}

- (void)selectAll:(id)sender {
    (void) sender;
    nui_event_push_key_ex(nui_window_id_for_view(self), 3, 1010, 0, 0, 0, 1, 0);
}

- (void)keyDown:(NSEvent *)event {
    NSTextInputContext *context;
    int window_id = nui_window_id_for_view(self);
    nu_select_window(window_id);
    NSUInteger flags = event.modifierFlags;
    unsigned short code = event.keyCode;
    g_key_input_handled = 0;
    g_active_key_event = event;
    g_active_key_code = code;
#ifdef NAXUI_MACOS_TEST_CONTROL
    nui_test_log_key_down(event);
#endif
    if (flags & (NSEventModifierFlagCommand | NSEventModifierFlagControl)) {
        nui_handle_key_event(event, window_id);
        g_active_key_event = nil;
        g_active_key_code = 0;
        return;
    }
    // AppKit's text input context consumes Space and Return before the
    // immediate-mode key path can activate a focused switch/select/tree.
    // During IME composition those keys must still go through AppKit, and
    // Space must remain text input when a text field owns Nax focus.
    if (g_preedit_active == 0 &&
        (code == 36 || code == 76 ||
         (code == 49 && !nui_active_context().a11yFocusEditable))) {
        nui_handle_key_event(event, window_id);
        g_active_key_event = nil;
        g_active_key_code = 0;
        return;
    }
    context = self.inputContext;
    if (context && [context handleEvent:event]) {
        g_active_key_event = nil;
        g_active_key_code = 0;
        return;
    }
    if (g_key_input_handled) {
        g_active_key_event = nil;
        g_active_key_code = 0;
        return;
    }
    nui_handle_key_event(event, window_id);
    g_active_key_event = nil;
    g_active_key_code = 0;
}

- (void)keyUp:(NSEvent *)event {
    int window_id = nui_window_id_for_view(self);
    nu_select_window(window_id);
    nui_handle_key_up_event(event, window_id);
}

- (void)insertText:(id)string replacementRange:(NSRange)replacementRange {
    NSString *text;
    const char *utf8;
    (void) replacementRange;
    int window_id = nui_window_id_for_view(self);
    nu_select_window(window_id);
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
    if (utf8 && utf8[0]) nui_event_push_text(window_id, utf8);
    nui_event_push_redraw(window_id);
#ifdef NAXUI_MACOS_TEST_CONTROL
    nui_test_emit_ime_state("commit", text);
#endif
}

- (void)doCommandBySelector:(SEL)selector {
    NSString *name = NSStringFromSelector(selector);
    int key = -1;
    int shift = 0;
    int window_id = nui_window_id_for_view(self);
    nu_select_window(window_id);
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
            if (g_active_key_event)
                nui_event_push_key_down(g_active_key_event, window_id,
                                        g_active_key_code, 27);
            else
                nui_event_push_key(window_id, 27, 0, 0, 0);
        }
        return;
    }
    if (key >= 0) {
        if (g_active_key_event)
            nui_event_push_key_down(g_active_key_event, window_id,
                                    g_active_key_code, key);
        else
            nui_event_push_key(window_id, key, shift, 0, 0);
    }
}

- (void)setMarkedText:(id)string selectedRange:(NSRange)selectedRange
    replacementRange:(NSRange)replacementRange {
    NSString *text;
    (void) replacementRange;
    nu_select_window(nui_window_id_for_view(self));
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
    int window_id = nui_window_id_for_view(self);
    double delta_x = event.scrollingDeltaX;
    double delta_y = event.scrollingDeltaY;
    int amount_x = 0;
    int amount_y = 0;
    nu_select_window(window_id);
    if (event.modifierFlags & NSEventModifierFlagShift) {
        amount_x = (int) lround((event.hasPreciseScrollingDeltas ? delta_y * 4.0 : delta_y * 40.0));
        delta_x = delta_y;
        delta_y = 0;
    } else {
        amount_x = (int) lround((event.hasPreciseScrollingDeltas ? delta_x * 4.0 : delta_x * 40.0));
        amount_y = (int) lround((event.hasPreciseScrollingDeltas ? delta_y * 4.0 : delta_y * 40.0));
    }
    if (amount_x == 0 && delta_x != 0) amount_x = delta_x > 0 ? 40 : -40;
    if (amount_y == 0 && delta_y != 0) amount_y = delta_y > 0 ? 40 : -40;
    nui_event_push_scroll(window_id, (int) floor(point.x), (int) floor(point.y),
                          amount_y, amount_x);
}

@end

@interface NaxUIDelegate : NSObject <NSWindowDelegate, NSApplicationDelegate>
- (void)nuiDesktopMenuAction:(NSMenuItem *)sender;
- (void)nuiTrayShow:(NSMenuItem *)sender;
- (void)nuiTrayHide:(NSMenuItem *)sender;
- (void)nuiTrayQuit:(NSMenuItem *)sender;
@end

@implementation NaxUIDelegate

- (void)nuiDesktopMenuAction:(NSMenuItem *)sender {
    int window_id;
    if (!sender) return;
    if (sender.tag == -1) {
        [self nuiTrayShow:sender];
        return;
    }
    if (sender.tag == -2) {
        [self nuiTrayHide:sender];
        return;
    }
    if (sender.tag == -3) {
        [self nuiTrayQuit:sender];
        return;
    }
    if (sender.tag <= 0) return;
    window_id = nui_focused_window_id();
    if (window_id < 0) return;
#ifdef NAXUI_MACOS_TEST_CONTROL
    printf("SMOKE action=desktop-menu token=%d window-id=%d kind=0\n",
           (int) sender.tag, window_id);
    fflush(stdout);
#endif
    nui_event_push_desktop(window_id, (int) sender.tag, 0);
}

- (void)nuiTrayShow:(NSMenuItem *)sender {
    int window_id;
    (void) sender;
    window_id = nui_focused_window_id();
    if (window_id >= 0) {
        nu_window_focus(window_id);
        printf("[NaxUI] macOS tray show window-id=%d\n", window_id);
    } else {
        printf("[NaxUI] macOS tray show ignored: no NaxUI window exists\n");
    }
    fflush(stdout);
}

- (void)nuiTrayHide:(NSMenuItem *)sender {
    NaxUIWindowContext *ctx;
    int window_id;
    (void) sender;
    window_id = nui_focused_window_id();
    if (window_id < 0) {
        printf("[NaxUI] macOS tray hide ignored: no NaxUI window exists\n");
        fflush(stdout);
        return;
    }
    ctx = g_windows[window_id];
    if (!ctx || !ctx.used || !ctx.window) {
        printf("[NaxUI] macOS tray hide failed: window id %d is missing\n",
               window_id);
        fflush(stdout);
        return;
    }
    [ctx.window orderOut:nil];
    printf("[NaxUI] macOS tray hide window-id=%d\n", window_id);
    fflush(stdout);
}

- (void)nuiTrayQuit:(NSMenuItem *)sender {
    (void) sender;
    printf("[NaxUI] macOS tray quit requested\n");
    fflush(stdout);
    if (g_quit_guard_armed && !g_quit_allowed) {
        nu_desktop_quit_request();
        return;
    }
    nui_event_push_quit();
}

- (void)application:(NSApplication *)application
    openURLs:(NSArray<NSURL *> *)urls {
    NSInteger i;
    (void) application;
    for (i = 0; i < (NSInteger) urls.count; i++) {
        nui_open_url_accept(urls[(NSUInteger) i], nu_window_count() > 0);
    }
}

- (BOOL)application:(NSApplication *)application
           openFile:(NSString *)filename {
    (void) application;
    return nui_open_file_accept(filename, nu_window_count() > 0) ? YES : NO;
}

- (void)application:(NSApplication *)application
          openFiles:(NSArray<NSString *> *)filenames {
    (void) application;
    for (NSString *filename in filenames) {
        nui_open_file_accept(filename, nu_window_count() > 0);
    }
    [application replyToOpenOrPrint:NSApplicationDelegateReplySuccess];
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)application
                    hasVisibleWindows:(BOOL)hasVisibleWindows {
    int window_id;
    (void) application;
    window_id = nui_focused_window_id();
    if (hasVisibleWindows && window_id >= 0) {
        nu_window_focus(window_id);
        return NO;
    }
    nui_activate_request(nu_window_count() > 0);
    return YES;
}

- (NSMenu *)applicationDockMenu:(NSApplication *)sender {
    (void) sender;
    return g_dock_menu;
}

- (NSApplicationTerminateReply)applicationShouldTerminate:
    (NSApplication *)sender {
    int window_id;
    (void) sender;
    if (g_quit_allowed || !g_quit_guard_armed) return NSTerminateNow;
    g_quit_pending = 1;
    window_id = nui_focused_window_id();
    if (window_id >= 0) {
        nu_window_focus(window_id);
        nui_event_push_lifecycle(NU_EVENT_QUIT_CANCEL, window_id);
    }
    printf("[NaxUI] macOS terminate intercepted pid=%d window-id=%d "
           "guard=%d target=-1\n",
           (int) getpid(), window_id, g_quit_guard_armed);
    fflush(stdout);
    return NSTerminateCancel;
}

- (void)applicationWillTerminate:(NSNotification *)notification {
    (void) notification;
    if (g_single_instance_listen_fd >= 0) {
        close(g_single_instance_listen_fd);
        g_single_instance_listen_fd = -1;
    }
    if (g_single_instance_socket_path[0]) {
        unlink(g_single_instance_socket_path);
        g_single_instance_socket_path[0] = 0;
    }
    if (g_single_instance_lock_fd >= 0) {
        flock(g_single_instance_lock_fd, LOCK_UN);
        close(g_single_instance_lock_fd);
        g_single_instance_lock_fd = -1;
    }
}

- (BOOL)windowShouldClose:(NSWindow *)sender {
    int window_id = nui_window_id_for_window(sender);
    if (g_tray_status_item && nu_window_count() <= 1) {
        [sender orderOut:nil];
        printf("[NaxUI] macOS tray kept last window alive: id=%d hidden\n",
               window_id);
        fflush(stdout);
        return NO;
    }
    if (!g_tray_status_item && g_quit_guard_armed &&
        nu_window_count() <= 1) {
        printf("[NaxUI] macOS last-window close intercepted: id=%d "
               "guard=1 target=-1\n",
               window_id);
        fflush(stdout);
        [NSApp terminate:nil];
        return NO;
    }
    if (window_id >= 0) nui_event_push_close(window_id);
    return NO;
}

- (void)windowDidResize:(NSNotification *)notification {
    int window_id = nui_window_id_for_window(notification.object);
    NaxUIWindowContext *ctx;
    NSRect bounds;
    if (window_id < 0) return;
    ctx = nui_window_context(window_id);
    if (!ctx.used || !ctx.view) return;
    bounds = ctx.view.bounds;
    [ctx.view updateTrackingAreas];
    nui_event_push_resize(window_id, (int) lround(NSWidth(bounds)),
                          (int) lround(NSHeight(bounds)));
}

- (void)windowDidMiniaturize:(NSNotification *)notification {
    int window_id = nui_window_id_for_window(notification.object);
    if (window_id < 0 || !g_windows[window_id]) return;
    atomic_store(&g_windows[window_id]->pending_mode, -1);
}

- (void)windowDidDeminiaturize:(NSNotification *)notification {
    int window_id = nui_window_id_for_window(notification.object);
    if (window_id < 0 || !g_windows[window_id]) return;
    atomic_store(&g_windows[window_id]->pending_mode, -1);
}

- (void)windowDidChangeBackingProperties:(NSNotification *)notification {
    nui_refresh_backing_scale(notification.object);
}

- (void)windowDidBecomeKey:(NSNotification *)notification {
    int window_id = nui_window_id_for_window(notification.object);
    NaxUIWindowContext *ctx;
    if (window_id < 0) return;
    ctx = nui_window_context(window_id);
    if (!ctx.used) return;
    g_active_window = window_id;
    [ctx.window setAcceptsMouseMovedEvents:YES];
    [ctx.view updateTrackingAreas];
    if (ctx.view.inputContext) [ctx.view.inputContext activate];
}

- (void)windowDidResignKey:(NSNotification *)notification {
    int window_id = nui_window_id_for_window(notification.object);
    NaxUIWindowContext *ctx;
    if (window_id < 0) return;
    ctx = nui_window_context(window_id);
    if (!ctx.used) return;
    nu_select_window(window_id);
    if (ctx.view.inputContext) [ctx.view.inputContext deactivate];
    nui_clear_preedit();
    nui_event_push_pointer_blur(window_id);
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:
    (NSApplication *)sender {
    (void) sender;
    return NO;
}

@end

static NSMenuItem *nui_standard_app_menu_item(void) {
    NSString *app_name = [[NSProcessInfo processInfo] processName];
    NSMenu *app_menu = [[NSMenu alloc] initWithTitle:app_name];
    NSMenuItem *app_item = [[NSMenuItem alloc] initWithTitle:app_name
                                                      action:nil
                                               keyEquivalent:@""];
    NSMenuItem *about = [[NSMenuItem alloc]
        initWithTitle:[@"About " stringByAppendingString:app_name]
               action:@selector(orderFrontStandardAboutPanel:)
        keyEquivalent:@""];
    NSMenuItem *quit = [[NSMenuItem alloc] initWithTitle:@"Quit"
                                                  action:@selector(terminate:)
                                           keyEquivalent:@"q"];
    [app_menu addItem:about];
    [app_menu addItem:[NSMenuItem separatorItem]];
    [app_menu addItem:quit];
    [app_item setSubmenu:app_menu];
    return app_item;
}

static NSMenuItem *nui_standard_edit_menu_item(void) {
    NSMenu *edit_menu = [[NSMenu alloc] initWithTitle:@"Edit"];
    NSMenuItem *edit_item = [[NSMenuItem alloc] initWithTitle:@"Edit"
                                                       action:nil
                                                keyEquivalent:@""];
    NSMenuItem *cut = [[NSMenuItem alloc] initWithTitle:@"Cut"
                                                 action:@selector(cut:)
                                          keyEquivalent:@"x"];
    NSMenuItem *copy = [[NSMenuItem alloc] initWithTitle:@"Copy"
                                                  action:@selector(copy:)
                                           keyEquivalent:@"c"];
    NSMenuItem *paste = [[NSMenuItem alloc] initWithTitle:@"Paste"
                                                   action:@selector(paste:)
                                            keyEquivalent:@"v"];
    NSMenuItem *select_all = [[NSMenuItem alloc]
        initWithTitle:@"Select All"
               action:@selector(selectAll:)
        keyEquivalent:@"a"];
    [edit_menu addItem:cut];
    [edit_menu addItem:copy];
    [edit_menu addItem:paste];
    [edit_menu addItem:[NSMenuItem separatorItem]];
    [edit_menu addItem:select_all];
    [edit_item setSubmenu:edit_menu];
    return edit_item;
}

static int nui_command_edit_shortcut(NSEvent *event) {
    NSString *plain;
    if (!(event.modifierFlags & NSEventModifierFlagCommand)) return 0;
    plain = [event.charactersIgnoringModifiers lowercaseString];
    if (plain.length == 1) {
        unichar key = [plain characterAtIndex:0];
        if (key == 'a' || key == 'c' || key == 'v' || key == 'x') return 1;
    }
    switch (event.keyCode) {
        case 0:
        case 7:
        case 8:
        case 9:
            return 1;
        default:
            return 0;
    }
}

static int nui_command_edit_up_key(unsigned short code) {
    return code == 0 || code == 7 || code == 8 || code == 9;
}

static void nui_install_command_shortcut_monitor(void) {
    if (g_command_shortcut_monitor) return;
    g_command_shortcut_monitor = [NSEvent
        addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown |
                                             NSEventMaskKeyUp
                                     handler:^NSEvent *(NSEvent *event) {
        NSWindow *window = NSApp.keyWindow;
        int window_id;
        if (!window ||
            ![window.contentView isKindOfClass:[NaxUIView class]])
            return event;
        window_id = nui_window_id_for_window(window);
        if (window_id < 0) return event;
        nu_select_window(window_id);
        if (event.type == NSEventTypeKeyDown) {
            if (!nui_command_edit_shortcut(event)) return event;
            nui_handle_key_event(event, window_id);
            return nil;
        }
        if (event.type == NSEventTypeKeyUp) {
            int has_token;
            unsigned short code = event.keyCode;
            if (!nui_command_edit_up_key(code)) return event;
            has_token = g_key_tokens[window_id][code] != 0;
            if (!has_token &&
                !(event.modifierFlags & NSEventModifierFlagCommand))
                return event;
            nui_handle_key_up_event(event, window_id);
            return nil;
        }
        return event;
    }];
}

static void nui_prepare_app(void) {
    NSMenu *main_menu;

    if (g_app) return;
    g_app = [NSApplication sharedApplication];
    [g_app setActivationPolicy:NSApplicationActivationPolicyRegular];
    g_delegate = [[NaxUIDelegate alloc] init];
    [g_app setDelegate:g_delegate];

    main_menu = [[NSMenu alloc] initWithTitle:@"Main"];
    [main_menu addItem:nui_standard_app_menu_item()];
    [main_menu addItem:nui_standard_edit_menu_item()];
    [g_app setMainMenu:main_menu];
    [g_app finishLaunching];
    nui_install_command_shortcut_monitor();
}

static void nui_copy_utf8_path(NSString *value) {
    const char *utf8;
    g_desktop_last_path[0] = 0;
    if (!value) return;
    utf8 = value.UTF8String;
    if (!utf8) return;
    snprintf(g_desktop_last_path, sizeof(g_desktop_last_path), "%s", utf8);
}

#ifdef NAXUI_MACOS_TEST_CONTROL
static NSMenu *nui_test_menu_root(const char *kind) {
    if (!kind) return nil;
    if (strcmp(kind, "context") == 0) return g_context_menu;
    if (strcmp(kind, "bar") == 0) return g_app ? g_app.mainMenu : nil;
    if (strcmp(kind, "tray") == 0) return g_tray_menu;
    if (strcmp(kind, "dock") == 0) return g_dock_menu;
    return nil;
}

static NSMenuItem *nui_test_menu_item_at(NSMenu *root, int *indices, int count) {
    NSMenu *menu = root;
    NSMenuItem *item = nil;
    if (!menu || count < 1) return nil;
    if (indices[0] < 0 || indices[0] >= (int) menu.numberOfItems) return nil;
    item = [menu itemAtIndex:indices[0]];
    for (int i = 1; i < count; i++) {
        NSMenu *submenu = item.submenu;
        if (!submenu || indices[i] < 0 ||
            indices[i] >= (int) submenu.numberOfItems) {
            return nil;
        }
        item = [submenu itemAtIndex:indices[i]];
    }
    return item;
}

static NSMenuItem *nui_test_find_menu_item_by_id(NSMenu *menu, NSString *ident) {
    if (!menu || !ident) return nil;
    for (NSMenuItem *item in menu.itemArray) {
        id represented = item.representedObject;
        if ([represented isKindOfClass:[NSString class]] &&
            [(NSString *) represented isEqualToString:ident]) {
            return item;
        }
        NSMenuItem *nested = nui_test_find_menu_item_by_id(item.submenu, ident);
        if (nested) return nested;
    }
    return nil;
}

static int nui_test_invoke_menu_item(NSMenuItem *item) {
    SEL action;
    id target;
    if (!item) return 0;
    action = item.action;
    target = item.target;
    if (!action) return 0;
    if (target && [target respondsToSelector:action]) {
        IMP implementation = [target methodForSelector:action];
        ((void (*)(id, SEL, id)) implementation)(target, action, item);
        return 1;
    }
    return [g_app sendAction:action to:nil from:item] ? 1 : 0;
}

static void nui_test_post_right_click(int x, int y) {
    NSPoint location;
    NSEvent *event;
    if (!g_window) return;
    location = NSMakePoint(x, nui_content_height() - y);
    event = [NSEvent mouseEventWithType:NSEventTypeRightMouseDown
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

static void nui_test_emit_desktop_state(void) {
    NSMenu *main_menu = g_app ? g_app.mainMenu : nil;
    printf("SMOKE desktop menu-supported=%d menu-bar-items=%lu "
           "context-items=%lu dialog-supported=%d notification-supported=%d "
           "hotkey-supported=%d hotkey-count=%d notification-blocker=%s\n",
           nu_desktop_supported(NU_DESKTOP_SERVICE_MENU),
           (unsigned long) (main_menu ? main_menu.numberOfItems : 0),
           (unsigned long) (g_context_menu ? g_context_menu.numberOfItems : 0),
           nu_desktop_supported(NU_DESKTOP_SERVICE_DIALOG),
           nu_desktop_supported(NU_DESKTOP_SERVICE_NOTIFICATION),
           nu_desktop_supported(NU_DESKTOP_SERVICE_HOTKEY),
           nu_desktop_hotkey_count(),
           nu_desktop_blocker(NU_DESKTOP_SERVICE_NOTIFICATION));
    fflush(stdout);
}

static void nui_test_emit_desktop_shell_state(void) {
    NSRect screen_frame = [NSScreen mainScreen].frame;
    NSRect button_frame = NSZeroRect;
    int sm_status = nui_sm_main_service_status();
    NSString *agent_path = nui_launch_agent_path();
    int agent_exists = agent_path.length > 0 &&
        [[NSFileManager defaultManager] fileExistsAtPath:agent_path] ? 1 : 0;
    if (g_tray_status_item && g_tray_status_item.button.window) {
        button_frame = g_tray_status_item.button.window.frame;
    }
    printf("SMOKE desktop-shell tray-supported=%d tray-active=%d "
           "status-item=%d tray-menu-items=%lu tray-button=%.1f,%.1f "
           "tray-button-visible=%d screen-height=%.1f "
           "deep-link-supported=%d recent-supported=%d "
           "start-at-login-supported=%d start-at-login-enabled=%d "
           "sm-status=%d launch-agent-exists=%d launch-agent-loaded=%d pid=%d\n",
           nu_desktop_tray_supported(),
           nu_desktop_tray_active(),
           g_tray_status_item ? 1 : 0,
           (unsigned long) (g_tray_menu ? g_tray_menu.numberOfItems : 0),
           g_tray_status_item ? NSMinX(button_frame) : 0.0,
           g_tray_status_item ? NSMinY(button_frame) : 0.0,
           g_tray_status_item && g_tray_status_item.visible ? 1 : 0,
           NSHeight(screen_frame),
           nu_desktop_deep_link_supported(),
           nu_desktop_recent_documents_supported(),
           nu_desktop_start_at_login_supported(),
           nu_desktop_start_at_login_enabled(),
           sm_status,
           agent_exists,
           nui_launch_agent_loaded(),
           (int) getpid());
    printf("SMOKE blocker service=tray text=%s\n",
           nu_desktop_tray_blocker());
    printf("SMOKE blocker service=deep-link text=%s\n",
           nu_desktop_deep_link_blocker());
    printf("SMOKE blocker service=recent-documents text=%s\n",
           nu_desktop_recent_documents_blocker());
    printf("SMOKE blocker service=start-at-login text=%s\n",
           nu_desktop_start_at_login_blocker());
    fflush(stdout);
}

static void nui_test_emit_lifecycle_state(void) {
    printf("SMOKE lifecycle single-instance-supported=%d relaunch-supported=%d "
           "dock-menu-supported=%d role=%d started=%d pending-files=%d "
           "pending-activate=%d open-file-error=%s quit-guard=%d "
           "quit-pending=%d quit-allowed=%d pid=%d\n",
           nu_desktop_single_instance_supported(),
           nu_desktop_supported(NU_DESKTOP_SERVICE_RELAUNCH),
           nu_desktop_dock_menu_supported(),
           g_single_instance_role, g_single_instance_started,
           g_open_file_count, g_activate_pending,
           nu_desktop_open_file_error(), g_quit_guard_armed,
           g_quit_pending, g_quit_allowed, (int) getpid());
    printf("SMOKE lifecycle state=%s\n",
           nu_desktop_single_instance_state());
    printf("SMOKE lifecycle blocker=single-instance:%s relaunch:%s dock:%s\n",
           nu_desktop_single_instance_blocker(),
           nu_desktop_relaunch_blocker(),
           nu_desktop_dock_menu_blocker());
    fflush(stdout);
}

static void nui_test_emit_dock_items(void) {
    printf("SMOKE dock-menu present=%d items=%lu\n",
           g_dock_menu ? 1 : 0,
           (unsigned long) (g_dock_menu ? g_dock_menu.numberOfItems : 0));
    if (g_dock_menu) {
        for (NSInteger i = 0; i < (NSInteger) g_dock_menu.numberOfItems; i++) {
            NSMenuItem *item = [g_dock_menu itemAtIndex:(NSUInteger) i];
            printf("SMOKE dock-item index=%ld separator=%d enabled=%d "
                   "token=%d id=%s title=%s\n",
                   (long) i,
                   item.isSeparatorItem ? 1 : 0,
                   item.isEnabled ? 1 : 0,
                   (int) item.tag,
                   [item.representedObject isKindOfClass:[NSString class]]
                       ? ((NSString *) item.representedObject).UTF8String
                       : "-",
                   item.title.UTF8String ?: "-");
        }
    }
    fflush(stdout);
}

static void nui_test_schedule_dock_cancel(NSMenu *menu, int delay_ms) {
    NSTimer *timer;
    if (!menu) return;
    timer = [NSTimer timerWithTimeInterval:(NSTimeInterval) delay_ms / 1000.0
                                   repeats:NO
                                     block:^(NSTimer *unused) {
        (void) unused;
        printf("SMOKE action=dock-menu-cancel\n");
        fflush(stdout);
        [menu cancelTracking];
    }];
    if (!timer) return;
    [[NSRunLoop mainRunLoop] addTimer:timer
                              forMode:NSRunLoopCommonModes];
    [[NSRunLoop mainRunLoop] addTimer:timer
                              forMode:NSEventTrackingRunLoopMode];
}

static int nui_test_popup_dock_menu(void) {
    NSMenu *menu;
    NSPoint point;
    const char *delay_env = getenv("NAXUI_MACOS_TEST_DELAY_MS");
    int delay_ms = delay_env && delay_env[0] ? atoi(delay_env) : 1500;
    if (!g_delegate || ![g_delegate respondsToSelector:
            @selector(applicationDockMenu:)]) {
        return 0;
    }
    menu = [g_delegate applicationDockMenu:g_app];
    if (!menu || menu.numberOfItems == 0) return 0;
    point = NSMakePoint(NSMidX([NSScreen mainScreen].frame) - 140.0, 90.0);
    nui_test_schedule_dock_cancel(menu, delay_ms);
    printf("SMOKE action=dock-open-menu opening=1 source=applicationDockMenu "
           "items=%lu\n",
           (unsigned long) menu.numberOfItems);
    fflush(stdout);
    [g_app activateIgnoringOtherApps:YES];
    [menu popUpMenuPositioningItem:nil atLocation:point inView:nil];
    return 1;
}

static void nui_test_emit_recent_documents(void) {
    const char *raw = nu_desktop_recent_documents();
    const char *at = raw;
    int count = 0;
    while (at && *at) {
        const char *end = strchr(at, '\n');
        int length = end ? (int) (end - at) : (int) strlen(at);
        printf("SMOKE recent-item index=%d path=%.*s\n", count, length, at);
        count++;
        at = end ? end + 1 : at + strlen(at);
    }
    printf("SMOKE recent-list count=%d supported=%d blocker=%s\n", count,
           nu_desktop_recent_documents_supported(),
           nu_desktop_recent_documents_blocker());
    fflush(stdout);
}

static void nui_test_schedule_tray_cancel(int delay_ms) {
    NSTimer *timer;
    if (!g_tray_menu) return;
    timer = [NSTimer timerWithTimeInterval:(NSTimeInterval) delay_ms / 1000.0
                                   repeats:NO
                                     block:^(NSTimer *unused) {
        (void) unused;
        printf("SMOKE action=tray-cancel\n");
        fflush(stdout);
        [g_tray_menu cancelTracking];
    }];
    if (!timer) return;
    [[NSRunLoop mainRunLoop] addTimer:timer
                              forMode:NSRunLoopCommonModes];
    [[NSRunLoop mainRunLoop] addTimer:timer
                              forMode:NSEventTrackingRunLoopMode];
}

static void nui_test_emit_window_visibility(int id) {
    NaxUIWindowContext *ctx;
    int visible = 0;
    int on_screen = 0;
    if (id >= 0 && id < NU_MAX_WINDOWS) {
        ctx = g_windows[id];
        if (ctx && ctx.used && ctx.window) {
            visible = ctx.window.isVisible ? 1 : 0;
            on_screen = ctx.window.isOnActiveSpace ? 1 : 0;
        }
    }
    printf("SMOKE window-visible id=%d exists=%d visible=%d on-active-space=%d\n",
           id, nu_window_exists(id), visible, on_screen);
    fflush(stdout);
}

static int nui_test_first_hotkey_token(void) {
    for (int i = 0; i < NU_DESKTOP_HOTKEY_MAX; i++) {
        if (g_hotkeys[i].used) return g_hotkeys[i].token;
    }
    return 0;
}

static void nui_test_schedule_menu_cancel(NSMenu *menu, int delay_ms) {
    NSTimer *timer;
    if (!menu) return;
    timer = [NSTimer timerWithTimeInterval:(NSTimeInterval) delay_ms / 1000.0
                                   repeats:NO
                                     block:^(NSTimer *unused) {
        (void) unused;
        printf("SMOKE action=context-cancel\n");
        fflush(stdout);
        [menu cancelTracking];
    }];
    if (!timer) return;
    [[NSRunLoop mainRunLoop] addTimer:timer
                              forMode:NSRunLoopCommonModes];
    [[NSRunLoop mainRunLoop] addTimer:timer
                              forMode:NSEventTrackingRunLoopMode];
}

static void nui_test_schedule_panel_cancel(NSWindow *panel) {
    NSTimer *timer;
    if (!panel) return;
    timer = [NSTimer timerWithTimeInterval:0.35
                                   repeats:NO
                                     block:^(NSTimer *unused) {
        (void) unused;
        if ([panel respondsToSelector:@selector(cancel:)]) {
            [(id) panel performSelector:@selector(cancel:) withObject:nil];
        } else {
            [NSApp stopModalWithCode:NSModalResponseCancel];
        }
    }];
    if (!timer) return;
    [[NSRunLoop mainRunLoop] addTimer:timer
                              forMode:NSModalPanelRunLoopMode];
    [[NSRunLoop mainRunLoop] addTimer:timer
                              forMode:NSRunLoopCommonModes];
}

static void nui_test_schedule_alert_button(NSAlert *alert, int index) {
    NSTimer *timer;
    if (!alert) return;
    timer = [NSTimer timerWithTimeInterval:0.25
                                   repeats:NO
                                     block:^(NSTimer *unused) {
        (void) unused;
        NSArray<NSButton *> *buttons = alert.buttons;
        int button_index = index;
        if (buttons.count > 0) {
            if (button_index < 0 || button_index >= (int) buttons.count) {
                button_index = 0;
            }
            [buttons[(NSUInteger) button_index] performClick:nil];
        } else {
            [alert.window performClose:nil];
        }
    }];
    if (!timer) return;
    [[NSRunLoop mainRunLoop] addTimer:timer
                              forMode:NSModalPanelRunLoopMode];
    [[NSRunLoop mainRunLoop] addTimer:timer
                              forMode:NSRunLoopCommonModes];
}
#endif

static void nui_copy_unescaped(const char *input, char *output, int capacity) {
    int at = 0;
    if (!output || capacity < 1) return;
    if (!input) {
        output[0] = 0;
        return;
    }
    while (*input && at + 1 < capacity) {
        if (*input == '\\' && input[1]) {
            input++;
            if (*input == 't') {
                output[at++] = '\t';
            } else if (*input == 'n') {
                output[at++] = '\n';
            } else if (*input == 'r') {
                output[at++] = '\r';
            } else {
                output[at++] = *input;
            }
            input++;
        } else {
            output[at++] = *input++;
        }
    }
    output[at] = 0;
}

static int nui_split_tabs(char *line, char **fields, int max_fields) {
    int count = 0;
    char *at;
    if (!line || max_fields < 1) return 0;
    fields[count++] = line;
    for (at = line; *at && count < max_fields; at++) {
        if (*at == '\t') {
            *at = 0;
            fields[count++] = at + 1;
        }
    }
    return count;
}

static NSString *nui_menu_key_equivalent(int key_code) {
    if (key_code >= 'A' && key_code <= 'Z') key_code += 32;
    if (key_code >= 32 && key_code <= 126 &&
        key_code != ' ' && key_code != '\t' && key_code != '\n') {
        return [NSString stringWithFormat:@"%c", (char) key_code];
    }
    switch (key_code) {
        case 1000: return [NSString stringWithFormat:@"%C", (unichar) NSLeftArrowFunctionKey];
        case 1001: return [NSString stringWithFormat:@"%C", (unichar) NSRightArrowFunctionKey];
        case 1002: return [NSString stringWithFormat:@"%C", (unichar) NSUpArrowFunctionKey];
        case 1003: return [NSString stringWithFormat:@"%C", (unichar) NSDownArrowFunctionKey];
        case 1004: return [NSString stringWithFormat:@"%C", (unichar) NSHomeFunctionKey];
        case 1005: return [NSString stringWithFormat:@"%C", (unichar) NSEndFunctionKey];
        case 1006: return [NSString stringWithFormat:@"%C", (unichar) NSPageUpFunctionKey];
        case 1007: return [NSString stringWithFormat:@"%C", (unichar) NSPageDownFunctionKey];
        case 1009: return [NSString stringWithFormat:@"%C", (unichar) 0x1b];
        default: break;
    }
    return nil;
}

static NSEventModifierFlags nui_menu_modifier_flags(int flags) {
    NSEventModifierFlags mask = 0;
    if (flags & 1) mask |= NSEventModifierFlagCommand;
    if (flags & 2) mask |= NSEventModifierFlagControl;
    if (flags & 4) mask |= NSEventModifierFlagOption;
    if (flags & 8) mask |= NSEventModifierFlagShift;
    if (flags & 16) mask |= NSEventModifierFlagCommand;
    return mask;
}

static int nui_install_menu_model(NSMenu *root, const char *model) {
    NSMenu *stack[NU_DESKTOP_MENU_DEPTH_MAX];
    char *copy;
    char *cursor;
    int i;
    if (!root) return 0;
    for (i = 0; i < NU_DESKTOP_MENU_DEPTH_MAX; i++) stack[i] = nil;
    stack[0] = root;
    if (!model || !model[0]) return 1;
    copy = strdup(model);
    if (!copy) return 0;
    cursor = copy;
    while (cursor && cursor[0]) {
        char *line = cursor;
        char *newline = strchr(cursor, '\n');
        char *fields[9];
        int count;
        int depth;
        int kind;
        int token;
        int checked;
        int disabled;
        int flags;
        int key_code;
        char id[512];
        char label[2048];
        NSMenu *parent;
        NSMenu *submenu = nil;
        NSMenuItem *item;
        NSString *ident;
        if (newline) {
            *newline = 0;
            cursor = newline + 1;
        } else {
            cursor = NULL;
        }
        if (!line[0]) continue;
        count = nui_split_tabs(line, fields, 9);
        if (count < 9) {
            free(copy);
            return 0;
        }
        depth = atoi(fields[0]);
        kind = atoi(fields[1]);
        token = atoi(fields[2]);
        checked = atoi(fields[3]);
        disabled = atoi(fields[4]);
        flags = atoi(fields[5]);
        key_code = atoi(fields[6]);
        nui_copy_unescaped(fields[7], id, sizeof(id));
        nui_copy_unescaped(fields[8], label, sizeof(label));
        if (depth < 0 || depth >= NU_DESKTOP_MENU_DEPTH_MAX) {
            free(copy);
            return 0;
        }
        parent = stack[depth];
        if (!parent) {
            free(copy);
            return 0;
        }
        if (kind == 3) {
            [parent addItem:[NSMenuItem separatorItem]];
            continue;
        }
        ident = [NSString stringWithUTF8String:id];
        if (!ident) ident = @"";
        item = [[NSMenuItem alloc] initWithTitle:[NSString stringWithUTF8String:label]
                                           action:nil
                                    keyEquivalent:@""];
        [item setRepresentedObject:ident];
        [item setTag:token];
        if (token > 0) {
            [item setAction:@selector(nuiDesktopMenuAction:)];
            [item setTarget:g_delegate];
        }
        if (kind == 1 || kind == 2) {
            [item setState:checked ? NSControlStateValueOn
                                    : NSControlStateValueOff];
        }
        if (disabled) [item setEnabled:NO];
        if (kind == 4) {
            submenu = [[NSMenu alloc] initWithTitle:[NSString stringWithUTF8String:label]];
            [item setSubmenu:submenu];
        }
        if (flags & (1 | 16)) {
            NSString *equivalent = nui_menu_key_equivalent(key_code);
            if (equivalent) {
                [item setKeyEquivalent:equivalent];
                [item setKeyEquivalentModifierMask:
                    nui_menu_modifier_flags(flags)];
            }
        }
        [parent addItem:item];
        if (kind == 4) {
            for (i = depth + 2; i < NU_DESKTOP_MENU_DEPTH_MAX; i++)
                stack[i] = nil;
            stack[depth + 1] = submenu;
        }
    }
    free(copy);
    return 1;
}

static NSString *nui_bundle_identifier(void) {
    NSString *identifier = [[NSBundle mainBundle] bundleIdentifier];
    return identifier ? identifier : @"";
}

static int nui_bundle_has_naxui_url_scheme(void) {
    NSArray *types;
    if (nui_bundle_identifier().length == 0) return 0;
    types = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleURLTypes"];
    if (![types isKindOfClass:[NSArray class]]) return 0;
    for (id entry in types) {
        NSDictionary *type;
        NSArray *schemes;
        if (![entry isKindOfClass:[NSDictionary class]]) continue;
        type = (NSDictionary *) entry;
        schemes = type[@"CFBundleURLSchemes"];
        if (![schemes isKindOfClass:[NSArray class]]) continue;
        for (id scheme in schemes) {
            if ([scheme isKindOfClass:[NSString class]] &&
                [(NSString *) scheme caseInsensitiveCompare:@"naxui"] ==
                    NSOrderedSame) {
                return 1;
            }
        }
    }
    return 0;
}

static int nui_deep_link_accept(NSURL *url, int running) {
    NSString *raw;
    NSString *scheme;
    int target;
    int deliver;
    if (!url) return 0;
    scheme = url.scheme;
    if (![scheme isKindOfClass:[NSString class]] ||
        [scheme caseInsensitiveCompare:@"naxui"] != NSOrderedSame) {
        printf("[NaxUI] macOS deep-link rejected scheme=%s url=%s\n",
               scheme ? scheme.UTF8String : "-",
               url.absoluteString ? url.absoluteString.UTF8String : "-");
        fflush(stdout);
        return 0;
    }
    raw = url.absoluteString;
    if (raw.length <= 6 || raw.length >= NU_DEEP_LINK_URL_MAX) {
        printf("[NaxUI] macOS deep-link rejected: URL is empty or too long\n");
        fflush(stdout);
        return 0;
    }
    if (!g_deep_link_queue) g_deep_link_queue = [NSMutableArray array];
    if (g_deep_link_queue.count >= NU_DEEP_LINK_MAX) {
        printf("[NaxUI] macOS deep-link rejected: queue is full (%d)\n",
               NU_DEEP_LINK_MAX);
        fflush(stdout);
        return 0;
    }
    [g_deep_link_queue addObject:raw];
    deliver = running && g_deep_link_first_view_taken;
    target = deliver ? nui_focused_window_id() : -1;
    if (target >= 0) {
        nu_window_focus(target);
        nui_event_push_lifecycle(NU_EVENT_OPEN_URL, target);
    }
    printf("[NaxUI] macOS deep-link received pid=%d url=%s target=%d "
           "running=%d queued=%lu\n",
           (int) getpid(), raw.UTF8String, target, deliver ? 1 : 0,
           (unsigned long) g_deep_link_queue.count);
    fflush(stdout);
    return 1;
}

static int nui_path_is_absolute(const char *path) {
    if (!path || path[0] != '/') return 0;
    return strlen(path) < NU_DESKTOP_PATH_MAX;
}

static int nui_path_has_naxdoc_extension(const char *path) {
    size_t length;
    const char *extension = ".naxdoc";
    size_t extension_length = strlen(extension);
    if (!path) return 0;
    length = strlen(path);
    if (length <= extension_length) return 0;
    return strcasecmp(path + length - extension_length, extension) == 0;
}

static int nui_path_has_control(const char *path) {
    const unsigned char *at;
    if (!path) return 1;
    for (at = (const unsigned char *) path; *at; at++) {
        if (*at < 32 || *at == 127) return 1;
    }
    return 0;
}

static void nui_open_file_set_error(const char *format, ...) {
    va_list args;
    g_open_file_pending_error = 1;
    va_start(args, format);
    vsnprintf(g_open_file_error, sizeof(g_open_file_error), format, args);
    va_end(args);
}

static int nui_open_file_enqueue(const char *path, int running) {
    struct stat info;
    int target = -1;
    int i;
    if (!path || !path[0]) {
        nui_open_file_set_error("cannot open an empty document path");
        return 0;
    }
    if (strlen(path) >= NU_DESKTOP_PATH_MAX || nui_path_has_control(path)) {
        nui_open_file_set_error(
            "the open-file path is empty, too long, or contains control bytes");
        return 0;
    }
    if (!nui_path_is_absolute(path)) {
        nui_open_file_set_error(
            "cannot open %s: the document path must be absolute", path);
        return 0;
    }
    if (!nui_path_has_naxdoc_extension(path)) {
        nui_open_file_set_error(
            "cannot open %s: only .naxdoc documents are supported", path);
        return 0;
    }
    for (i = 0; i < g_open_file_count; i++) {
        int index = (g_open_file_head + i) % NU_OPEN_FILE_MAX;
        if (strcmp(g_open_files[index], path) == 0) {
            return 1;
        }
    }
    if (g_open_file_count >= NU_OPEN_FILE_MAX) {
        nui_open_file_set_error(
            "the open-file queue is full; the document was not accepted");
        return 0;
    }
    g_open_file_pending_error = 0;
    g_open_file_error[0] = 0;
    if (stat(path, &info) != 0) {
        nui_open_file_set_error(
            "cannot open %s: the file does not exist", path);
    } else if (!S_ISREG(info.st_mode)) {
        nui_open_file_set_error(
            "cannot open %s: the path is not a regular file", path);
    }
    snprintf(g_open_files[g_open_file_tail], NU_DESKTOP_PATH_MAX, "%s", path);
    g_open_file_tail = (g_open_file_tail + 1) % NU_OPEN_FILE_MAX;
    g_open_file_count++;
    if (running) {
        target = nui_focused_window_id();
        if (target >= 0) {
            nu_window_focus(target);
            nui_event_push_lifecycle(NU_EVENT_OPEN_FILE, target);
        }
    }
    printf("[NaxUI] macOS open-file received pid=%d path=%s pending=%d "
           "target=%d error=%s\n",
           (int) getpid(), path, g_open_file_count, target,
           g_open_file_pending_error ? g_open_file_error : "");
    fflush(stdout);
    return 1;
}

static int nui_open_file_accept(NSString *path, int running) {
    NSString *normalized;
    if (!path) return 0;
    normalized = path.stringByStandardizingPath ?: path;
    return nui_open_file_enqueue(normalized.UTF8String ?: "", running);
}

static int nui_open_url_accept(NSURL *url, int running) {
    NSString *path;
    if (!url) return 0;
    if (url.isFileURL) {
        path = url.path;
        return path.length > 0
            ? nui_open_file_enqueue(path.UTF8String, running)
            : 0;
    }
    return nui_deep_link_accept(url, running);
}

static int nui_activate_request(int running) {
    int target = -1;
    g_activate_pending = 1;
    snprintf(g_activate_take_buffer, sizeof(g_activate_take_buffer), "%s",
             "activate");
    if (running) {
        target = nui_focused_window_id();
        if (target >= 0) {
            nu_window_focus(target);
            nui_event_push_lifecycle(NU_EVENT_ACTIVATE, target);
        }
    }
    printf("[NaxUI] macOS activate received pid=%d pending=1 target=%d\n",
           (int) getpid(), target);
    fflush(stdout);
    return 1;
}

static void nui_single_instance_set_error(const char *format, ...) {
    va_list args;
    va_start(args, format);
    vsnprintf(g_single_instance_error, sizeof(g_single_instance_error),
              format, args);
    va_end(args);
}

static void nui_hash_hex(const char *text, char output[17]) {
    uint64_t hash = 1469598103934665603ULL;
    const unsigned char *at = (const unsigned char *) (text ? text : "");
    while (*at) {
        hash ^= *at++;
        hash *= 1099511628211ULL;
    }
    snprintf(output, 17, "%016llx", (unsigned long long) hash);
}

static NSString *nui_application_support_directory(void) {
    NSFileManager *manager = [NSFileManager defaultManager];
    NSURL *base = [manager URLForDirectory:NSApplicationSupportDirectory
                                  inDomain:NSUserDomainMask
                         appropriateForURL:nil
                                    create:YES
                                     error:NULL];
    NSString *directory;
    if (!base) {
        base = [NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES];
    }
    directory = [[base.path stringByAppendingPathComponent:@"NaxUI"]
        stringByAppendingPathComponent:@"SingleInstance"];
    if (![manager createDirectoryAtPath:directory
            withIntermediateDirectories:YES
                             attributes:@{NSFilePosixPermissions: @0700}
                                  error:NULL]) {
        directory = [NSTemporaryDirectory()
            stringByAppendingPathComponent:@"NaxUI-SingleInstance"];
        [manager createDirectoryAtPath:directory
            withIntermediateDirectories:YES
                             attributes:@{NSFilePosixPermissions: @0700}
                                  error:NULL];
    }
    return directory;
}

static NSString *nui_single_instance_identity(const char *provided) {
    NSString *identity = nil;
    NSString *executable;
    char resolved[PATH_MAX];
    if (provided && provided[0]) {
        identity = [NSString stringWithUTF8String:provided];
    }
    if (!identity || identity.length == 0) {
        identity = nui_bundle_identifier();
    }
    if (identity.length == 0) {
        executable = [NSBundle mainBundle].executablePath;
        if (executable.length == 0) {
            NSArray<NSString *> *arguments = [NSProcessInfo processInfo].arguments;
            if (arguments.count > 0) executable = arguments[0];
        }
        if (executable.length > 0 &&
            realpath(executable.UTF8String, resolved)) {
            identity = [NSString stringWithUTF8String:resolved];
        } else {
            identity = executable ?: @"naxui-unknown-executable";
        }
    }
    return identity;
}

static void nui_single_instance_paths(const char *provided) {
    NSString *identity = nui_single_instance_identity(provided);
    char hash[17];
    NSString *directory;
    NSString *lock_path;
    NSString *socket_path;
    if (!identity) identity = @"naxui-unknown-executable";
    snprintf(g_single_instance_identity, sizeof(g_single_instance_identity),
             "%s", identity.UTF8String ?: "unknown");
    directory = nui_application_support_directory();
    nui_hash_hex(identity.UTF8String ?: "unknown", hash);
    lock_path = [directory stringByAppendingPathComponent:
        [NSString stringWithFormat:@"naxui-%u-%s.lock", getuid(), hash]];
    socket_path = [directory stringByAppendingPathComponent:
        [NSString stringWithFormat:@"naxui-%u-%s.sock", getuid(), hash]];
    if (socket_path.length >= sizeof(((struct sockaddr_un *) 0)->sun_path) - 1) {
        socket_path = [NSTemporaryDirectory() stringByAppendingPathComponent:
            [NSString stringWithFormat:@"naxui-%u-%s.sock", getuid(), hash]];
    }
    snprintf(g_single_instance_lock_path, sizeof(g_single_instance_lock_path),
             "%s", lock_path.UTF8String ?: "");
    snprintf(g_single_instance_socket_path,
             sizeof(g_single_instance_socket_path), "%s",
             socket_path.UTF8String ?: "");
}

static void nui_single_instance_capture_arguments(void) {
    NSArray<NSString *> *arguments;
    NSInteger i;
    if (g_launch_args_captured) return;
    g_launch_args_captured = 1;
    arguments = [NSProcessInfo processInfo].arguments;
    for (i = 1; i < (NSInteger) arguments.count; i++) {
        NSString *argument = arguments[(NSUInteger) i];
        NSString *value = nil;
        NSURL *url;
        if ([argument hasPrefix:@"--open-file="]) {
            value = [argument substringFromIndex:12];
        } else if ([argument isEqualToString:@"--open-file"] &&
                   i + 1 < (NSInteger) arguments.count) {
            value = arguments[(NSUInteger) ++i];
        } else if ([argument hasPrefix:@"-psn_"]) {
            continue;
        } else if (nui_path_has_naxdoc_extension(argument.UTF8String)) {
            value = argument;
        } else if ([argument.lowercaseString hasPrefix:@"naxui:"]) {
            url = [NSURL URLWithString:argument];
            if (url) nui_deep_link_accept(url, 0);
            continue;
        }
        if (value.length > 0) {
            nui_open_file_enqueue(value.stringByStandardizingPath.UTF8String,
                                  0);
        }
    }
}

static void nui_secondary_wait_for_launch(void) {
    int waited_ms = 0;
    if (g_open_file_count > 0 ||
        (g_deep_link_queue && g_deep_link_queue.count > 0)) {
        return;
    }
    while (waited_ms < 1200) {
        nui_pump_events();
        if (g_open_file_count > 0 ||
            (g_deep_link_queue && g_deep_link_queue.count > 0)) {
            return;
        }
        usleep(20000);
        waited_ms += 20;
    }
}

static int nui_socket_connect_timeout(const char *path, int timeout_ms) {
    struct sockaddr_un address;
    struct pollfd poll_fd;
    int fd;
    int flags;
    int error = 0;
    socklen_t error_length = sizeof(error);
    if (!path || !path[0]) return -1;
    fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return -1;
    {
        int one = 1;
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
    }
    flags = fcntl(fd, F_GETFL, 0);
    if (flags >= 0) fcntl(fd, F_SETFL, flags | O_NONBLOCK);
    memset(&address, 0, sizeof(address));
    address.sun_family = AF_UNIX;
    snprintf(address.sun_path, sizeof(address.sun_path), "%s", path);
    if (connect(fd, (struct sockaddr *) &address, sizeof(address)) == 0) {
        return fd;
    }
    if (errno != EINPROGRESS && errno != EALREADY) {
        close(fd);
        return -1;
    }
    memset(&poll_fd, 0, sizeof(poll_fd));
    poll_fd.fd = fd;
    poll_fd.events = POLLOUT;
    if (poll(&poll_fd, 1, timeout_ms) <= 0) {
        close(fd);
        errno = ETIMEDOUT;
        return -1;
    }
    if (getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &error_length) != 0 ||
        error != 0) {
        close(fd);
        errno = error ? error : ECONNREFUSED;
        return -1;
    }
    return fd;
}

static int nui_socket_write_all(int fd, const char *data, size_t length) {
    size_t offset = 0;
    while (offset < length) {
        ssize_t written = write(fd, data + offset, length - offset);
        if (written < 0 && (errno == EINTR || errno == EAGAIN)) continue;
        if (written <= 0) return 0;
        offset += (size_t) written;
    }
    return 1;
}

static int nui_socket_read_line(int fd, char *buffer, int capacity,
                                int timeout_ms) {
    int used = 0;
    int elapsed = 0;
    while (used + 1 < capacity) {
        struct pollfd poll_fd;
        ssize_t count;
        memset(&poll_fd, 0, sizeof(poll_fd));
        poll_fd.fd = fd;
        poll_fd.events = POLLIN;
        int ready = poll(&poll_fd, 1, timeout_ms - elapsed > 10
            ? 10
            : (timeout_ms - elapsed));
        if (ready < 0) {
            if (errno == EINTR) continue;
            return -1;
        }
        if (ready == 0) {
            elapsed += 10;
            if (elapsed >= timeout_ms) {
                buffer[used] = 0;
                return -2;
            }
            continue;
        }
        count = read(fd, buffer + used, (size_t) (capacity - used - 1));
        if (count < 0 && (errno == EINTR || errno == EAGAIN)) continue;
        if (count <= 0) {
            buffer[used] = 0;
            return used > 0 ? used : 0;
        }
        used += (int) count;
        if (memchr(buffer, '\n', (size_t) used)) {
            buffer[used] = 0;
            return used;
        }
        elapsed += 10;
        if (elapsed >= timeout_ms) {
            buffer[used] = 0;
            return -2;
        }
    }
    buffer[used] = 0;
    return -3;
}

static int nui_handoff_process_message(char *message) {
    static const char magic[] = "NAXUI-HANDOFF/1\n";
    char *body;
    char *newline;
    size_t length;
    if (!message) return 0;
    length = strlen(message);
    if (length == 0 || length > NU_HANDOFF_MESSAGE_MAX ||
        strncmp(message, magic, sizeof(magic) - 1) != 0) {
        return 0;
    }
    body = message + sizeof(magic) - 1;
    newline = strchr(body, '\n');
    if (newline) *newline = 0;
    if (strchr(body, '\r')) return 0;
    if (strcmp(body, "ACTIVATE") == 0) {
        return nui_activate_request(nu_window_count() > 0);
    }
    if (strncmp(body, "OPEN_FILE\t", 10) == 0) {
        const char *path = body + 10;
        struct stat info;
        if (!nui_path_is_absolute(path) || !nui_path_has_naxdoc_extension(path) ||
            nui_path_has_control(path)) {
            return -2;
        }
        if (stat(path, &info) != 0 || !S_ISREG(info.st_mode)) {
            return -3;
        }
        return nui_open_file_enqueue(path, nu_window_count() > 0) ? 1 : -4;
    }
    if (strncmp(body, "OPEN_URL\t", 9) == 0) {
        const char *raw = body + 9;
        NSString *value;
        NSURL *url;
        if (!raw[0] || strlen(raw) >= NU_DEEP_LINK_URL_MAX ||
            nui_path_has_control(raw) ||
            strncasecmp(raw, "naxui:", 6) != 0) {
            return -5;
        }
        value = [NSString stringWithUTF8String:raw];
        url = value ? [NSURL URLWithString:value] : nil;
        return nui_open_url_accept(url, nu_window_count() > 0) ? 1 : -6;
    }
    return -7;
}

static void nui_handoff_send_ack(int fd, int result) {
    char ack[NU_HANDOFF_ACK_MAX];
    if (result == 1) {
        snprintf(ack, sizeof(ack), "OK\n");
    } else if (result == -3) {
        snprintf(ack, sizeof(ack),
                 "ERR\tthe handoff file does not exist or is not a regular file\n");
    } else if (result == -2) {
        snprintf(ack, sizeof(ack),
                 "ERR\tthe handoff OPEN_FILE path is invalid or not a .naxdoc\n");
    } else if (result == -5 || result == -6) {
        snprintf(ack, sizeof(ack),
                 "ERR\tthe handoff OPEN_URL value is not a valid naxui: URL\n");
    } else if (result == -4) {
        snprintf(ack, sizeof(ack),
                 "ERR\tthe primary open-file queue is full\n");
    } else {
        snprintf(ack, sizeof(ack),
                 "ERR\tthe handoff message has an unknown or invalid request kind\n");
    }
    nui_socket_write_all(fd, ack, strlen(ack));
}

static int nui_single_instance_pump(void) {
    int accepted = 0;
    if (g_single_instance_listen_fd < 0 ||
        g_single_instance_role != NU_DESKTOP_SINGLE_INSTANCE_PRIMARY) {
        return 0;
    }
    while (accepted < 4) {
        char message[NU_HANDOFF_MESSAGE_MAX + 2];
        int client;
        int received;
        int result;
        client = accept(g_single_instance_listen_fd, NULL, NULL);
        if (client < 0) break;
        accepted++;
        {
            int one = 1;
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
        }
        int flags = fcntl(client, F_GETFL, 0);
        if (flags >= 0) fcntl(client, F_SETFL, flags | O_NONBLOCK);
        received = nui_socket_read_line(client, message, sizeof(message), 400);
        result = received > 0 ? nui_handoff_process_message(message) : -1;
        nui_handoff_send_ack(client, result);
        close(client);
        printf("[NaxUI] macOS single-instance handoff pid=%d result=%d "
               "pending-files=%d pending-activate=%d\n",
               (int) getpid(), result, g_open_file_count, g_activate_pending);
        fflush(stdout);
    }
    if (accepted > 0) [g_app activateIgnoringOtherApps:YES];
    return accepted;
}

static NSString *nui_launch_agent_label(void) {
    return nui_bundle_identifier();
}

static NSString *nui_launch_agent_path(void) {
    NSString *label = nui_launch_agent_label();
    NSString *agents;
    if (label.length == 0) return nil;
    agents = [[NSHomeDirectory() stringByAppendingPathComponent:@"Library"]
        stringByAppendingPathComponent:@"LaunchAgents"];
    return [agents stringByAppendingPathComponent:
        [label stringByAppendingString:@".plist"]];
}

static int nui_run_launchctl(NSArray<NSString *> *arguments, NSString **output) {
    NSTask *task = [[NSTask alloc] init];
    NSPipe *pipe = [NSPipe pipe];
    NSData *data;
    int status = -1;
    task.launchPath = @"/bin/launchctl";
    task.arguments = arguments;
    task.standardOutput = pipe;
    task.standardError = pipe;
    @try {
        [task launch];
        [task waitUntilExit];
        status = task.terminationStatus;
        data = [pipe.fileHandleForReading readDataToEndOfFile];
        if (output) {
            *output = [[NSString alloc] initWithData:data
                                            encoding:NSUTF8StringEncoding];
        }
    } @catch (NSException *exception) {
        if (output) *output = exception.reason ?: @"launchctl failed";
        return -1;
    }
    return status == 0 ? 1 : 0;
}

static int nui_launch_agent_loaded(void) {
    NSString *label = nui_launch_agent_label();
    NSString *domain;
    if (label.length == 0) return 0;
    domain = [NSString stringWithFormat:@"gui/%u/%@", getuid(), label];
    return nui_run_launchctl(@[@"print", domain], NULL);
}

static int nui_sm_main_service_status(void) {
    if (NSClassFromString(@"SMAppService") == nil) return -1;
    return (int) [SMAppService mainAppService].status;
}

static NSString *nui_sm_status_name(int status) {
    switch (status) {
        case SMAppServiceStatusNotRegistered: return @"not-registered";
        case SMAppServiceStatusEnabled: return @"enabled";
        case SMAppServiceStatusRequiresApproval: return @"requires-approval";
        case SMAppServiceStatusNotFound: return @"not-found";
        default: return @"unavailable";
    }
}

static int nui_start_at_login_supported(void) {
    if (nui_bundle_identifier().length == 0) return 0;
    return [NSBundle mainBundle].executablePath.length > 0 ? 1 : 0;
}

static int nui_start_at_login_agent_enabled(void) {
    if (nui_bundle_identifier().length == 0) return 0;
    return nui_launch_agent_loaded() ? 1 : 0;
}

static int nui_start_at_login_enabled_state(void) {
    int sm_status;
    if (!nui_start_at_login_supported()) return 0;
    sm_status = nui_sm_main_service_status();
    if (sm_status == SMAppServiceStatusEnabled) return 1;
    return nui_start_at_login_agent_enabled();
}

static int nui_write_launch_agent(NSString **error_text) {
    NSString *label = nui_launch_agent_label();
    NSString *path = nui_launch_agent_path();
    NSString *executable = [NSBundle mainBundle].executablePath;
    NSString *directory;
    NSDictionary *plist;
    NSData *data;
    NSError *error = nil;
    if (label.length == 0 || path.length == 0 || executable.length == 0) {
        if (error_text) *error_text = @"bundle identity or executable is missing";
        return 0;
    }
    directory = [path stringByDeletingLastPathComponent];
    if (![[NSFileManager defaultManager]
            createDirectoryAtPath:directory
       withIntermediateDirectories:YES
                        attributes:nil
                             error:&error]) {
        if (error_text) *error_text = error.localizedDescription ?: @"could not create LaunchAgents directory";
        return 0;
    }
    plist = @{
        @"Label": label,
        @"ProgramArguments": @[executable],
        @"RunAtLoad": @YES,
        @"ProcessType": @"Interactive",
        @"LimitLoadToSessionType": @"Aqua",
    };
    data = [NSPropertyListSerialization
        dataWithPropertyList:plist
                      format:NSPropertyListXMLFormat_v1_0
                     options:0
                       error:&error];
    if (!data || ![data writeToFile:path atomically:YES]) {
        if (error_text) *error_text = error.localizedDescription ?: @"could not write LaunchAgent plist";
        return 0;
    }
    return 1;
}

static int nui_remove_launch_agent(void) {
    NSString *label = nui_launch_agent_label();
    NSString *path = nui_launch_agent_path();
    NSString *domain;
    NSString *output = nil;
    if (label.length == 0 || path.length == 0) return 0;
    domain = [NSString stringWithFormat:@"gui/%u/%@", getuid(), label];
    nui_run_launchctl(@[@"bootout", domain], &output);
    [[NSFileManager defaultManager] removeItemAtPath:path error:NULL];
    return !nui_launch_agent_loaded();
}

int nu_desktop_supported(int service) {
    switch (service) {
        case NU_DESKTOP_SERVICE_MENU:
        case NU_DESKTOP_SERVICE_DIALOG:
        case NU_DESKTOP_SERVICE_HOTKEY:
            return 1;
        case NU_DESKTOP_SERVICE_TRAY:
            return NSClassFromString(@"NSStatusItem") != nil;
        case NU_DESKTOP_SERVICE_DEEP_LINK:
            return nui_bundle_has_naxui_url_scheme();
        case NU_DESKTOP_SERVICE_RECENT_DOCUMENTS:
            return nui_bundle_identifier().length > 0 &&
                NSClassFromString(@"NSDocumentController") != nil;
        case NU_DESKTOP_SERVICE_START_AT_LOGIN:
            return nui_start_at_login_supported();
        case NU_DESKTOP_SERVICE_SINGLE_INSTANCE:
            return 1;
        case NU_DESKTOP_SERVICE_RELAUNCH:
            return [[NSBundle mainBundle] executablePath].length > 0;
        case NU_DESKTOP_SERVICE_DOCK_MENU:
            return NSClassFromString(@"NSMenu") != nil;
        case NU_DESKTOP_SERVICE_NOTIFICATION: {
            NSString *bundle_id = [[NSBundle mainBundle] bundleIdentifier];
            return bundle_id.length > 0 &&
                NSClassFromString(@"UNUserNotificationCenter") != nil;
        }
        default:
            return 0;
    }
}

const char *nu_desktop_blocker(int service) {
    if (service == NU_DESKTOP_SERVICE_NOTIFICATION) {
        NSString *bundle_id = [[NSBundle mainBundle] bundleIdentifier];
        if (bundle_id.length == 0) {
            return "macOS notifications require an .app bundle with a "
                   "CFBundleIdentifier and a UserNotifications authorization "
                   "grant; a raw Nax executable has no notification identity";
        }
        if (NSClassFromString(@"UNUserNotificationCenter") == nil) {
            return "UNUserNotificationCenter is unavailable on this macOS host";
        }
        if (g_notification_blocker[0]) return g_notification_blocker;
        return "";
    }
    if (service == NU_DESKTOP_SERVICE_MENU ||
        service == NU_DESKTOP_SERVICE_DIALOG ||
        service == NU_DESKTOP_SERVICE_HOTKEY) {
        return "";
    }
    if (service == NU_DESKTOP_SERVICE_TRAY) {
        if (NSClassFromString(@"NSStatusItem") == nil) {
            return "AppKit NSStatusItem is unavailable on this macOS host";
        }
        return "";
    }
    if (service == NU_DESKTOP_SERVICE_DEEP_LINK) {
        if (nui_bundle_identifier().length == 0) {
            snprintf(g_deep_link_blocker, sizeof(g_deep_link_blocker),
                     "%s",
                     "macOS URL deep links require a packaged .app with a "
                     "CFBundleIdentifier; a raw Nax executable cannot receive "
                     "LaunchServices naxui: URLs. Register the built .app and "
                     "open it with the naxui: scheme.");
            return g_deep_link_blocker;
        }
        if (!nui_bundle_has_naxui_url_scheme()) {
            return "the packaged .app Info.plist is missing CFBundleURLTypes "
                   "with a CFBundleURLSchemes entry for naxui";
        }
        return "";
    }
    if (service == NU_DESKTOP_SERVICE_RECENT_DOCUMENTS) {
        if (nui_bundle_identifier().length == 0) {
            snprintf(g_recent_documents_blocker,
                     sizeof(g_recent_documents_blocker), "%s",
                     "macOS recent documents require a packaged .app with a "
                     "CFBundleIdentifier; a raw Nax executable has no "
                     "NSDocumentController application identity");
            return g_recent_documents_blocker;
        }
        if (NSClassFromString(@"NSDocumentController") == nil) {
            return "NSDocumentController is unavailable on this macOS host";
        }
        return "";
    }
    if (service == NU_DESKTOP_SERVICE_START_AT_LOGIN) {
        if (nui_bundle_identifier().length == 0) {
            snprintf(g_start_at_login_blocker,
                     sizeof(g_start_at_login_blocker), "%s",
                     "macOS start-at-login requires a packaged .app with a "
                     "CFBundleIdentifier and bundle executable; a raw Nax "
                     "executable has no stable login item identity");
            return g_start_at_login_blocker;
        }
        if ([NSBundle mainBundle].executablePath.length == 0) {
            return "the .app bundle has no executable path for SMAppService "
                   "or a per-user LaunchAgent";
        }
        if (g_start_at_login_blocker[0]) return g_start_at_login_blocker;
        return "";
    }
    if (service == NU_DESKTOP_SERVICE_SINGLE_INSTANCE) {
        return g_single_instance_error;
    }
    if (service == NU_DESKTOP_SERVICE_RELAUNCH) {
        return g_relaunch_blocker;
    }
    if (service == NU_DESKTOP_SERVICE_DOCK_MENU) {
        if (NSClassFromString(@"NSMenu") == nil) {
            return "AppKit NSMenu is unavailable on this macOS host";
        }
        return "";
    }
    return "unknown desktop service";
}

int nu_desktop_set_menu(int menu_kind, const char *model) {
    NSMenu *menu;
    if (menu_kind != NU_DESKTOP_MENU_BAR &&
        menu_kind != NU_DESKTOP_MENU_CONTEXT &&
        menu_kind != NU_DESKTOP_MENU_DOCK) {
        return 0;
    }
    nui_prepare_app();
    menu = [[NSMenu alloc] initWithTitle:
        menu_kind == NU_DESKTOP_MENU_BAR ? @"Main" :
        (menu_kind == NU_DESKTOP_MENU_DOCK ? @"Dock" : @"Context")];
    if (!nui_install_menu_model(menu, model)) return 0;
    if (menu_kind == NU_DESKTOP_MENU_CONTEXT) {
        g_context_menu = menu;
        return 1;
    }
    if (menu_kind == NU_DESKTOP_MENU_DOCK) {
        g_dock_menu = menu;
        return 1;
    }
    {
        NSMenu *main_menu = [[NSMenu alloc] initWithTitle:@"Main"];
        [main_menu addItem:nui_standard_app_menu_item()];
        [main_menu addItem:nui_standard_edit_menu_item()];
        while (menu.numberOfItems > 0) {
            NSMenuItem *item = [menu itemAtIndex:0];
            [menu removeItem:item];
            [main_menu addItem:item];
        }
        [g_app setMainMenu:main_menu];
    }
    return 1;
}

int nu_desktop_tray_supported(void) {
    return nu_desktop_supported(NU_DESKTOP_SERVICE_TRAY);
}

const char *nu_desktop_tray_blocker(void) {
    return nu_desktop_blocker(NU_DESKTOP_SERVICE_TRAY);
}

int nu_desktop_tray_active(void) {
    return g_tray_status_item ? 1 : 0;
}

int nu_desktop_clear_tray(void) {
    if (g_tray_status_item) {
        [[NSStatusBar systemStatusBar] removeStatusItem:g_tray_status_item];
        g_tray_status_item = nil;
    }
    g_tray_menu = nil;
    return 1;
}

int nu_desktop_set_tray(const char *model) {
    NSMenu *menu;
    NSMenuItem *show;
    NSMenuItem *hide;
    NSMenuItem *quit;
    if (!nu_desktop_tray_supported()) return 0;
    @autoreleasepool {
        nu_desktop_clear_tray();
        nui_prepare_app();
        menu = [[NSMenu alloc] initWithTitle:@"NaxUI Tray"];
        if (!nui_install_menu_model(menu, model ? model : "")) return 0;

        show = [[NSMenuItem alloc] initWithTitle:@"Show NaxUI Window"
                                          action:@selector(nuiDesktopMenuAction:)
                                   keyEquivalent:@""];
        show.tag = -1;
        show.target = g_delegate;
        show.representedObject = @"tray.show";
        hide = [[NSMenuItem alloc] initWithTitle:@"Hide NaxUI Window"
                                          action:@selector(nuiDesktopMenuAction:)
                                   keyEquivalent:@""];
        hide.tag = -2;
        hide.target = g_delegate;
        hide.representedObject = @"tray.hide";
        quit = [[NSMenuItem alloc] initWithTitle:@"Quit NaxUI"
                                          action:@selector(nuiDesktopMenuAction:)
                                   keyEquivalent:@""];
        quit.tag = -3;
        quit.target = g_delegate;
        quit.representedObject = @"tray.quit";
        [menu insertItem:show atIndex:0];
        [menu insertItem:hide atIndex:1];
        [menu insertItem:[NSMenuItem separatorItem] atIndex:2];
        [menu addItem:[NSMenuItem separatorItem]];
        [menu addItem:quit];

        g_tray_status_item = [[NSStatusBar systemStatusBar]
            statusItemWithLength:NSVariableStatusItemLength];
        if (!g_tray_status_item) return 0;
        g_tray_status_item.button.title = @"NaxUI";
        g_tray_status_item.button.toolTip = @"NaxUI desktop shell";
        g_tray_status_item.menu = menu;
        g_tray_menu = menu;
        g_tray_status_item.visible = YES;
    }
    return 1;
}

int nu_desktop_tray_show(int id) {
    return nu_window_focus(id);
}

int nu_desktop_tray_hide(int id) {
    NaxUIWindowContext *ctx;
    if (id < 0 || id >= NU_MAX_WINDOWS) {
        fprintf(stderr,
                "[NaxUI] tray hide failed: window id %d is outside [0,%d]\n",
                id, NU_MAX_WINDOWS - 1);
        return 0;
    }
    ctx = g_windows[id];
    if (!ctx || !ctx.used || !ctx.window) {
        fprintf(stderr,
                "[NaxUI] tray hide failed: window id %d does not exist\n", id);
        return 0;
    }
    [ctx.window orderOut:nil];
    return 1;
}

int nu_desktop_tray_focus(int id) {
    return nu_window_focus(id);
}

int nu_desktop_tray_quit(void) {
    if (!nu_desktop_tray_supported()) return 0;
    if (g_quit_guard_armed && !g_quit_allowed) {
        return nu_desktop_quit_request();
    }
    nui_event_push_quit();
    return 1;
}

int nu_desktop_deep_link_supported(void) {
    return nu_desktop_supported(NU_DESKTOP_SERVICE_DEEP_LINK);
}

const char *nu_desktop_deep_link_blocker(void) {
    return nu_desktop_blocker(NU_DESKTOP_SERVICE_DEEP_LINK);
}

const char *nu_desktop_take_deep_link(void) {
    NSString *raw;
    g_deep_link_take_buffer[0] = 0;
    g_deep_link_first_view_taken = 1;
    if (!g_deep_link_queue || g_deep_link_queue.count == 0) {
        return g_deep_link_take_buffer;
    }
    raw = g_deep_link_queue[0];
    [g_deep_link_queue removeObjectAtIndex:0];
    snprintf(g_deep_link_take_buffer, sizeof(g_deep_link_take_buffer), "%s",
             raw.UTF8String ? raw.UTF8String : "");
    return g_deep_link_take_buffer;
}

int nu_desktop_recent_documents_supported(void) {
    return nu_desktop_supported(NU_DESKTOP_SERVICE_RECENT_DOCUMENTS);
}

const char *nu_desktop_recent_documents_blocker(void) {
    return nu_desktop_blocker(NU_DESKTOP_SERVICE_RECENT_DOCUMENTS);
}

int nu_desktop_note_recent_document(const char *path) {
    NSString *candidate;
    NSString *resolved_candidate;
    NSURL *url;
    BOOL is_directory = NO;
    if (!nu_desktop_recent_documents_supported() || !path || !path[0]) {
        return 0;
    }
    @autoreleasepool {
        candidate = [NSString stringWithUTF8String:path];
        if (!candidate || candidate.length == 0) return 0;
        candidate = candidate.stringByStandardizingPath;
        if (![[NSFileManager defaultManager]
                fileExistsAtPath:candidate
                     isDirectory:&is_directory] ||
            is_directory) {
            return 0;
        }
        url = [NSURL fileURLWithPath:candidate isDirectory:NO];
        url = url.URLByResolvingSymlinksInPath ?: url;
        resolved_candidate = url.path ?: candidate;
        [[NSDocumentController sharedDocumentController]
            noteNewRecentDocumentURL:url];
        for (NSURL *recent in
             [NSDocumentController sharedDocumentController].recentDocumentURLs) {
            NSString *recent_path = recent.path;
            NSString *resolved_recent =
                recent.URLByResolvingSymlinksInPath.path ?: recent_path;
            if ([recent_path isEqualToString:candidate] ||
                [recent_path isEqualToString:resolved_candidate] ||
                [resolved_recent isEqualToString:resolved_candidate]) {
                return 1;
            }
        }
    }
    return 0;
}

const char *nu_desktop_recent_documents(void) {
    NSMutableArray<NSString *> *paths;
    g_recent_documents_buffer[0] = 0;
    if (!nu_desktop_recent_documents_supported()) {
        return g_recent_documents_buffer;
    }
    @autoreleasepool {
        size_t used = 0;
        paths = [NSMutableArray array];
        for (NSURL *url in
             [NSDocumentController sharedDocumentController].recentDocumentURLs) {
            NSString *path = url.path;
            if (path.length == 0 || [path containsString:@"\n"] ||
                [paths containsObject:path]) {
                continue;
            }
            [paths addObject:path];
            if (paths.count >= NU_RECENT_DOCUMENTS_MAX) break;
        }
        for (NSString *path in paths) {
            const char *utf8 = path.UTF8String;
            size_t length;
            if (!utf8) continue;
            length = strlen(utf8);
            if (used > 0 && used + 1 >= sizeof(g_recent_documents_buffer))
                break;
            if (used > 0) g_recent_documents_buffer[used++] = '\n';
            if (used + length >= sizeof(g_recent_documents_buffer)) break;
            memcpy(g_recent_documents_buffer + used, utf8, length);
            used += length;
            g_recent_documents_buffer[used] = 0;
        }
    }
    return g_recent_documents_buffer;
}

int nu_desktop_clear_recent_documents(void) {
    if (!nu_desktop_recent_documents_supported()) return 0;
    @autoreleasepool {
        [[NSDocumentController sharedDocumentController]
            clearRecentDocuments:nil];
    }
    return 1;
}

int nu_desktop_start_at_login_supported(void) {
    return nu_desktop_supported(NU_DESKTOP_SERVICE_START_AT_LOGIN);
}

const char *nu_desktop_start_at_login_blocker(void) {
    return nu_desktop_blocker(NU_DESKTOP_SERVICE_START_AT_LOGIN);
}

int nu_desktop_start_at_login_enabled(void) {
    return nui_start_at_login_enabled_state();
}

int nu_desktop_set_start_at_login(int enabled) {
    NSString *error_text = nil;
    NSString *output = nil;
    NSString *domain;
    int sm_status;
    int bootstrap;
    if (!nu_desktop_start_at_login_supported()) return 0;
    g_start_at_login_blocker[0] = 0;
    if (enabled) {
        if (nui_start_at_login_enabled_state()) return 1;
        sm_status = nui_sm_main_service_status();
        if (sm_status >= 0) {
            NSError *error = nil;
            SMAppService *service = [SMAppService mainAppService];
            if (service.status == SMAppServiceStatusEnabled) return 1;
            if ([service registerAndReturnError:&error] &&
                service.status == SMAppServiceStatusEnabled) {
                return 1;
            }
            snprintf(g_start_at_login_blocker,
                     sizeof(g_start_at_login_blocker),
                     "SMAppService registration did not reach Enabled "
                     "(status=%s%s%s); falling back to a per-user LaunchAgent",
                     nui_sm_status_name(service.status).UTF8String,
                     error ? "; error=" : "",
                     error ? error.localizedDescription.UTF8String : "");
        }
        if (!nui_write_launch_agent(&error_text)) {
            snprintf(g_start_at_login_blocker,
                     sizeof(g_start_at_login_blocker),
                     "SMAppService/LaunchAgent enable failed: %s",
                     error_text ? error_text.UTF8String
                                : "could not write the LaunchAgent plist");
            return 0;
        }
        domain = [NSString stringWithFormat:@"gui/%u/%@", getuid(),
                  nui_launch_agent_label()];
        nui_run_launchctl(@[@"bootout", domain], NULL);
        bootstrap = nui_run_launchctl(
            @[@"bootstrap", domain, nui_launch_agent_path()], &output);
        if (!bootstrap || !nui_launch_agent_loaded()) {
            nui_remove_launch_agent();
            snprintf(g_start_at_login_blocker,
                     sizeof(g_start_at_login_blocker),
                     "launchctl bootstrap failed for %s: %s",
                     nui_launch_agent_path().UTF8String,
                     output ? output.UTF8String : "no output");
            return 0;
        }
        return 1;
    }

    sm_status = nui_sm_main_service_status();
    if (sm_status == SMAppServiceStatusEnabled ||
        sm_status == SMAppServiceStatusRequiresApproval) {
        NSError *error = nil;
        [[SMAppService mainAppService] unregisterAndReturnError:&error];
        if (error) {
            snprintf(g_start_at_login_blocker,
                     sizeof(g_start_at_login_blocker),
                     "SMAppService unregister failed: %s",
                     error.localizedDescription.UTF8String);
        }
    }
    if (!nui_remove_launch_agent()) {
        snprintf(g_start_at_login_blocker,
                 sizeof(g_start_at_login_blocker),
                 "the per-user LaunchAgent %s is still loaded after bootout",
                 nui_launch_agent_path().UTF8String);
        return 0;
    }
    sm_status = nui_sm_main_service_status();
    if (sm_status == SMAppServiceStatusEnabled ||
        nui_start_at_login_enabled_state()) {
        snprintf(g_start_at_login_blocker,
                 sizeof(g_start_at_login_blocker),
                 "start-at-login is still enabled after disable "
                 "(SMAppService status=%s, LaunchAgent loaded=%d)",
                 nui_sm_status_name(sm_status).UTF8String,
                 nui_launch_agent_loaded());
        return 0;
    }
    return 1;
}

int nu_desktop_single_instance_supported(void) {
    return 1;
}

const char *nu_desktop_single_instance_blocker(void) {
    if (g_single_instance_error[0]) return g_single_instance_error;
    return "";
}

int nu_desktop_single_instance_start(const char *identity) {
    int lock_fd;
    int socket_fd = -1;
    int flags;
    struct sockaddr_un address;
    if (g_single_instance_started) return g_single_instance_role;
    nui_prepare_app();
    nui_single_instance_paths(identity);
    nui_single_instance_capture_arguments();
    if (!g_single_instance_lock_path[0]) {
        nui_single_instance_set_error(
            "single-instance start failed: no per-user lock path is available");
        g_single_instance_role = NU_DESKTOP_SINGLE_INSTANCE_ERROR;
        g_single_instance_started = 1;
        return g_single_instance_role;
    }
    lock_fd = open(g_single_instance_lock_path,
                   O_CREAT | O_RDWR | O_CLOEXEC, 0600);
    if (lock_fd < 0) {
        nui_single_instance_set_error(
            "single-instance lock open failed for %s: %s",
            g_single_instance_lock_path, strerror(errno));
        g_single_instance_role = NU_DESKTOP_SINGLE_INSTANCE_ERROR;
        g_single_instance_started = 1;
        return g_single_instance_role;
    }
    if (flock(lock_fd, LOCK_EX | LOCK_NB) != 0) {
        int lock_error = errno;
        close(lock_fd);
        if (lock_error == EWOULDBLOCK || lock_error == EAGAIN) {
            g_single_instance_role = NU_DESKTOP_SINGLE_INSTANCE_SECONDARY;
            snprintf(g_single_instance_state,
                     sizeof(g_single_instance_state),
                     "secondary uid=%u identity=%s socket=%s",
                     getuid(), g_single_instance_identity,
                     g_single_instance_socket_path);
            g_single_instance_started = 1;
            printf("[NaxUI] macOS single-instance role=secondary pid=%d "
                   "identity=%s socket=%s\n",
                   (int) getpid(), g_single_instance_identity,
                   g_single_instance_socket_path);
            fflush(stdout);
            nui_secondary_wait_for_launch();
            return g_single_instance_role;
        }
        nui_single_instance_set_error(
            "single-instance lock acquisition failed for %s: %s",
            g_single_instance_lock_path, strerror(lock_error));
        g_single_instance_role = NU_DESKTOP_SINGLE_INSTANCE_ERROR;
        g_single_instance_started = 1;
        return g_single_instance_role;
    }

    unlink(g_single_instance_socket_path);
    socket_fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (socket_fd < 0) {
        nui_single_instance_set_error(
            "single-instance UNIX socket creation failed: %s",
            strerror(errno));
        flock(lock_fd, LOCK_UN);
        close(lock_fd);
        g_single_instance_role = NU_DESKTOP_SINGLE_INSTANCE_ERROR;
        g_single_instance_started = 1;
        return g_single_instance_role;
    }
    memset(&address, 0, sizeof(address));
    address.sun_family = AF_UNIX;
    snprintf(address.sun_path, sizeof(address.sun_path), "%s",
             g_single_instance_socket_path);
    if (bind(socket_fd, (struct sockaddr *) &address, sizeof(address)) != 0 ||
        listen(socket_fd, 8) != 0) {
        nui_single_instance_set_error(
            "single-instance socket bind/listen failed for %s: %s",
            g_single_instance_socket_path, strerror(errno));
        close(socket_fd);
        unlink(g_single_instance_socket_path);
        flock(lock_fd, LOCK_UN);
        close(lock_fd);
        g_single_instance_role = NU_DESKTOP_SINGLE_INSTANCE_ERROR;
        g_single_instance_started = 1;
        return g_single_instance_role;
    }
    chmod(g_single_instance_socket_path, 0600);
    flags = fcntl(socket_fd, F_GETFL, 0);
    if (flags >= 0) fcntl(socket_fd, F_SETFL, flags | O_NONBLOCK);
    g_single_instance_lock_fd = lock_fd;
    g_single_instance_listen_fd = socket_fd;
    g_single_instance_role = NU_DESKTOP_SINGLE_INSTANCE_PRIMARY;
    g_single_instance_started = 1;
    snprintf(g_single_instance_state, sizeof(g_single_instance_state),
             "primary uid=%u identity=%s socket=%s lock=%s",
             getuid(), g_single_instance_identity,
             g_single_instance_socket_path, g_single_instance_lock_path);
    printf("[NaxUI] macOS single-instance role=primary pid=%d identity=%s "
           "socket=%s\n",
           (int) getpid(), g_single_instance_identity,
           g_single_instance_socket_path);
    fflush(stdout);
    nui_pump_events();
    return g_single_instance_role;
}

const char *nu_desktop_single_instance_state(void) {
    return g_single_instance_state;
}

int nu_desktop_single_instance_handoff(int kind, const char *value) {
    static const char magic[] = "NAXUI-HANDOFF/1\n";
    char message[NU_HANDOFF_MESSAGE_MAX + 1];
    char ack[NU_HANDOFF_ACK_MAX];
    const char *operation;
    int fd;
    int received;
    g_single_instance_error[0] = 0;
    if (!g_single_instance_socket_path[0]) {
        nui_single_instance_set_error(
            "single-instance handoff failed: the primary socket path is "
            "unavailable; the request was not silently dropped");
        return 0;
    }
    if (kind == NU_DESKTOP_HANDOFF_OPEN_FILE) {
        if (!value || !nui_path_is_absolute(value) ||
            !nui_path_has_naxdoc_extension(value) ||
            nui_path_has_control(value)) {
            nui_single_instance_set_error(
                "single-instance handoff failed: the OPEN_FILE path is not "
                "an absolute .naxdoc path; the request was not silently dropped");
            return 0;
        }
        snprintf(message, sizeof(message), "%sOPEN_FILE\t%s\n", magic, value);
        operation = "open-file";
    } else if (kind == NU_DESKTOP_HANDOFF_OPEN_URL) {
        if (!value || strlen(value) >= NU_DEEP_LINK_URL_MAX ||
            nui_path_has_control(value) ||
            strncasecmp(value, "naxui:", 6) != 0) {
            nui_single_instance_set_error(
                "single-instance handoff failed: the OPEN_URL value is not "
                "a valid naxui: URL; the request was not silently dropped");
            return 0;
        }
        snprintf(message, sizeof(message), "%sOPEN_URL\t%s\n", magic, value);
        operation = "open-url";
    } else if (kind == NU_DESKTOP_HANDOFF_ACTIVATE) {
        snprintf(message, sizeof(message), "%sACTIVATE\n", magic);
        operation = "activate";
    } else {
        nui_single_instance_set_error(
            "single-instance handoff failed: unknown request kind %d; the "
            "request was not silently dropped",
            kind);
        return 0;
    }
    if (strlen(message) > NU_HANDOFF_MESSAGE_MAX) {
        nui_single_instance_set_error(
            "single-instance handoff failed: the request exceeds %d bytes; "
            "the request was not silently dropped",
            NU_HANDOFF_MESSAGE_MAX);
        return 0;
    }
    fd = nui_socket_connect_timeout(g_single_instance_socket_path,
                                    NU_SINGLE_INSTANCE_CONNECT_MS);
    if (fd < 0) {
        nui_single_instance_set_error(
            "single-instance %s handoff failed: primary socket %s is "
            "unreachable (%s); the request was not silently dropped",
            operation, g_single_instance_socket_path, strerror(errno));
        return 0;
    }
    if (!nui_socket_write_all(fd, message, strlen(message))) {
        nui_single_instance_set_error(
            "single-instance %s handoff failed while sending to %s: %s; "
            "the request was not silently dropped",
            operation, g_single_instance_socket_path, strerror(errno));
        close(fd);
        return 0;
    }
    received = nui_socket_read_line(fd, ack, sizeof(ack),
                                    NU_SINGLE_INSTANCE_ACK_MS);
    close(fd);
    if (received > 0 && strncmp(ack, "OK", 2) == 0) {
        printf("[NaxUI] macOS single-instance handoff operation=%s ack=OK "
               "pid=%d\n",
               operation, (int) getpid());
        fflush(stdout);
        return 1;
    }
    if (received > 0 && strncmp(ack, "ERR\t", 4) == 0) {
        char detail[NU_HANDOFF_ACK_MAX];
        char *newline;
        snprintf(detail, sizeof(detail), "%s", ack + 4);
        newline = strpbrk(detail, "\r\n");
        if (newline) *newline = 0;
        nui_single_instance_set_error(
            "single-instance %s handoff was rejected: %s; the request was "
            "not silently dropped",
            operation, detail);
        return 0;
    }
    if (received == -2) {
        nui_single_instance_set_error(
            "single-instance %s handoff timed out after %d ms while waiting "
            "for %s; the request was not silently dropped",
            operation, NU_SINGLE_INSTANCE_ACK_MS,
            g_single_instance_socket_path);
        return 0;
    }
    nui_single_instance_set_error(
        "single-instance %s handoff received an invalid acknowledgement "
        "from %s; the request was not silently dropped",
        operation, g_single_instance_socket_path);
    return 0;
}

const char *nu_desktop_take_open_file(void) {
    g_open_file_take_buffer[0] = 0;
    if (g_open_file_count <= 0) return g_open_file_take_buffer;
    snprintf(g_open_file_take_buffer, sizeof(g_open_file_take_buffer), "%s",
             g_open_files[g_open_file_head]);
    g_open_files[g_open_file_head][0] = 0;
    g_open_file_head = (g_open_file_head + 1) % NU_OPEN_FILE_MAX;
    g_open_file_count--;
    return g_open_file_take_buffer;
}

const char *nu_desktop_open_file_error(void) {
    return g_open_file_pending_error ? g_open_file_error : "";
}

int nu_desktop_open_file_pending(void) {
    return g_open_file_count;
}

const char *nu_desktop_take_activate(void) {
    if (!g_activate_pending) return "";
    g_activate_pending = 0;
    snprintf(g_activate_take_buffer, sizeof(g_activate_take_buffer), "%s",
             "activate");
    return g_activate_take_buffer;
}

int nu_desktop_activate_pending(void) {
    return g_activate_pending;
}

int nu_desktop_set_quit_guard(int armed) {
    g_quit_guard_armed = armed ? 1 : 0;
    if (!g_quit_guard_armed) g_quit_pending = 0;
    return 1;
}

int nu_desktop_quit_guard_armed(void) {
    return g_quit_guard_armed;
}

int nu_desktop_quit_request(void) {
    nui_prepare_app();
    printf("[NaxUI] macOS quit requested pid=%d guard=%d allowed=%d\n",
           (int) getpid(), g_quit_guard_armed, g_quit_allowed);
    fflush(stdout);
    [g_app terminate:nil];
    return 1;
}

int nu_desktop_quit_pending(void) {
    return g_quit_pending;
}

int nu_desktop_quit_allow(void) {
    nui_prepare_app();
    g_quit_allowed = 1;
    g_quit_guard_armed = 0;
    g_quit_pending = 0;
    printf("[NaxUI] macOS quit allowed pid=%d target=-1\n", (int) getpid());
    fflush(stdout);
    [g_app terminate:nil];
    return 1;
}

int nu_desktop_quit_cancel_pending(void) {
    if (!g_quit_pending) return 0;
    g_quit_pending = 0;
    g_quit_allowed = 0;
    printf("[NaxUI] macOS quit pending request cancelled pid=%d guard=%d\n",
           (int) getpid(), g_quit_guard_armed);
    fflush(stdout);
    return 1;
}

static int nui_relaunch_argument_valid(const char *argument) {
    const unsigned char *at;
    if (!argument || !argument[0]) return 0;
    if (strlen(argument) >= NU_DESKTOP_PATH_MAX) return 0;
    for (at = (const unsigned char *) argument; *at; at++) {
        if (*at < 32 || *at == 127) return 0;
    }
    return 1;
}

int nu_desktop_relaunch(const char *arguments) {
    NSString *bundle_path = [NSBundle mainBundle].bundlePath;
    NSString *executable = [NSBundle mainBundle].executablePath;
    int use_bundle = nui_bundle_identifier().length > 0 &&
        [bundle_path hasSuffix:@".app"];
    char *parsed[NU_RELAUNCH_ARG_MAX + 1];
    int argument_count = 0;
    char *cursor;
    char *copy;
    pid_t pid;
    pid_t old_pid = getpid();
    g_relaunch_blocker[0] = 0;
    if (g_quit_guard_armed && !g_quit_allowed) {
        snprintf(g_relaunch_blocker, sizeof(g_relaunch_blocker),
                 "relaunch refused while dirty documents are protected; save "
                 "or discard them before requesting relaunch");
        return 0;
    }
    if (!use_bundle && executable.length == 0) {
        snprintf(g_relaunch_blocker, sizeof(g_relaunch_blocker),
                 "relaunch has no .app bundle or raw executable path");
        return 0;
    }
    if (!use_bundle && access(executable.UTF8String, X_OK) != 0) {
        snprintf(g_relaunch_blocker, sizeof(g_relaunch_blocker),
                 "relaunch executable %s is not executable: %s",
                 executable.UTF8String, strerror(errno));
        return 0;
    }
    copy = strdup(arguments ? arguments : "");
    if (!copy) {
        snprintf(g_relaunch_blocker, sizeof(g_relaunch_blocker),
                 "relaunch could not allocate its argument list");
        return 0;
    }
    cursor = copy;
    while (cursor && *cursor) {
        char *line = cursor;
        char *newline = strchr(cursor, '\n');
        if (newline) {
            *newline = 0;
            cursor = newline + 1;
        } else {
            cursor = NULL;
        }
        if (!line[0]) continue;
        if (argument_count >= NU_RELAUNCH_ARG_MAX ||
            !nui_relaunch_argument_valid(line)) {
            free(copy);
            snprintf(g_relaunch_blocker, sizeof(g_relaunch_blocker),
                     "relaunch arguments exceed %d entries or contain an "
                     "empty/control-bearing value",
                     NU_RELAUNCH_ARG_MAX);
            return 0;
        }
        parsed[argument_count] = strdup(line);
        if (!parsed[argument_count]) {
            for (int i = 0; i < argument_count; i++) free(parsed[i]);
            free(copy);
            snprintf(g_relaunch_blocker, sizeof(g_relaunch_blocker),
                     "relaunch could not copy its argument list");
            return 0;
        }
        argument_count++;
        if (!newline) break;
    }
    pid = fork();
    if (pid < 0) {
        for (int i = 0; i < argument_count; i++) free(parsed[i]);
        free(copy);
        snprintf(g_relaunch_blocker, sizeof(g_relaunch_blocker),
                 "relaunch helper fork failed: %s", strerror(errno));
        return 0;
    }
    if (pid == 0) {
        int waited_ms = 0;
        if (g_single_instance_listen_fd >= 0)
            close(g_single_instance_listen_fd);
        if (g_single_instance_lock_fd >= 0)
            close(g_single_instance_lock_fd);
        signal(SIGPIPE, SIG_IGN);
        while (waited_ms < NU_RELAUNCH_WAIT_MS) {
            if (kill(old_pid, 0) != 0 && errno == ESRCH) break;
            usleep(100000);
            waited_ms += 100;
        }
        if (use_bundle) {
            char *open_args[NU_RELAUNCH_ARG_MAX + 6];
            int at = 0;
            open_args[at++] = (char *) "/usr/bin/open";
            open_args[at++] = (char *) "-na";
            open_args[at++] = (char *) bundle_path.UTF8String;
            open_args[at++] = (char *) "--args";
            for (int i = 0; i < argument_count; i++)
                open_args[at++] = parsed[i];
            open_args[at] = NULL;
            execv("/usr/bin/open", open_args);
        } else {
            char *raw_args[NU_RELAUNCH_ARG_MAX + 2];
            int at = 0;
            raw_args[at++] = (char *) executable.UTF8String;
            for (int i = 0; i < argument_count; i++)
                raw_args[at++] = parsed[i];
            raw_args[at] = NULL;
            execv(executable.UTF8String, raw_args);
        }
        _exit(127);
    }
    for (int i = 0; i < argument_count; i++) free(parsed[i]);
    free(copy);
    g_quit_allowed = 1;
    g_quit_guard_armed = 0;
    g_quit_pending = 0;
    printf("[NaxUI] macOS relaunch scheduled pid=%d helper=%d target=%s "
           "arguments=%d wait-ms=%d\n",
           (int) getpid(), (int) pid,
           use_bundle ? bundle_path.UTF8String : executable.UTF8String,
           argument_count, NU_RELAUNCH_WAIT_MS);
    fflush(stdout);
    [g_app terminate:nil];
    return 1;
}

const char *nu_desktop_relaunch_blocker(void) {
    return g_relaunch_blocker;
}

int nu_desktop_dock_menu_supported(void) {
    return 1;
}

const char *nu_desktop_dock_menu_blocker(void) {
    return "";
}

static int nui_desktop_show_context_menu(NSPoint point) {
    if (!g_context_menu || g_context_menu.numberOfItems == 0 ||
        !g_view || !g_window) {
        return 0;
    }
    [g_window makeKeyAndOrderFront:nil];
    [g_context_menu popUpMenuPositioningItem:nil
                                  atLocation:point
                                      inView:g_view];
    return 1;
}

int nu_desktop_popup_context_menu(int x, int y) {
    return nui_desktop_show_context_menu(NSMakePoint(x, y));
}

const char *nu_desktop_last_path(void) {
    return g_desktop_last_path;
}

static NSArray<NSString *> *nui_allowed_types(const char *extensions) {
    NSMutableArray<NSString *> *types = [NSMutableArray array];
    const char *at = extensions;
    if (!extensions || !extensions[0]) return nil;
    while (*at) {
        const char *start = at;
        const char *end;
        NSString *value;
        while (*at && *at != ',' && *at != ';' && *at != ' ') at++;
        end = at;
        while (*start == '.' || *start == '*' || *start == ' ') start++;
        if (end > start) {
            value = [[NSString alloc] initWithBytes:start
                                             length:(NSUInteger) (end - start)
                                           encoding:NSUTF8StringEncoding];
            if (value.length > 0) [types addObject:value];
        }
        while (*at == ',' || *at == ';' || *at == ' ') at++;
    }
    return types.count > 0 ? types : nil;
}

int nu_desktop_open_file(const char *title, const char *extensions) {
    NSOpenPanel *panel;
    NSArray<NSString *> *types;
    if (![NSThread isMainThread]) return 0;
    nui_prepare_app();
#ifdef NAXUI_MACOS_TEST_CONTROL
    if (g_test_open_override && g_test_open_path[0]) {
        snprintf(g_desktop_last_path, sizeof(g_desktop_last_path), "%s",
                 g_test_open_path);
        g_test_open_override = 0;
        printf("SMOKE action=open-panel-override path=%s\n",
               g_desktop_last_path);
        fflush(stdout);
        return 1;
    }
#endif
    panel = [NSOpenPanel openPanel];
    [panel setTitle:title ? [NSString stringWithUTF8String:title] : @"Open File"];
    [panel setCanChooseFiles:YES];
    [panel setCanChooseDirectories:NO];
    [panel setAllowsMultipleSelection:NO];
    types = nui_allowed_types(extensions);
    if (types) [panel setAllowedFileTypes:types];
#ifdef NAXUI_MACOS_TEST_CONTROL
    if (getenv("NAXUI_MACOS_AUTO_DIALOGS")) {
        nui_test_schedule_panel_cancel(panel);
    }
#endif
    if ([panel runModal] == NSModalResponseOK) {
        nui_copy_utf8_path(panel.URL.path);
        return g_desktop_last_path[0] ? 1 : 0;
    }
    g_desktop_last_path[0] = 0;
    return 0;
}

int nu_desktop_save_file(const char *title, const char *default_name,
                         const char *extensions) {
    NSSavePanel *panel;
    NSArray<NSString *> *types;
    if (![NSThread isMainThread]) return 0;
    nui_prepare_app();
#ifdef NAXUI_MACOS_TEST_CONTROL
    if (g_test_save_override && g_test_save_path[0]) {
        snprintf(g_desktop_last_path, sizeof(g_desktop_last_path), "%s",
                 g_test_save_path);
        g_test_save_override = 0;
        printf("SMOKE action=save-panel-override path=%s\n",
               g_desktop_last_path);
        fflush(stdout);
        return 1;
    }
#endif
    panel = [NSSavePanel savePanel];
    [panel setTitle:title ? [NSString stringWithUTF8String:title] : @"Save File"];
    if (default_name && default_name[0]) {
        [panel setNameFieldStringValue:
            [NSString stringWithUTF8String:default_name]];
    }
    types = nui_allowed_types(extensions);
    if (types) [panel setAllowedFileTypes:types];
#ifdef NAXUI_MACOS_TEST_CONTROL
    if (getenv("NAXUI_MACOS_AUTO_DIALOGS")) {
        nui_test_schedule_panel_cancel(panel);
    }
#endif
    if ([panel runModal] == NSModalResponseOK) {
        nui_copy_utf8_path(panel.URL.path);
        return g_desktop_last_path[0] ? 1 : 0;
    }
    g_desktop_last_path[0] = 0;
    return 0;
}

static void nui_alert_auto_choose(NSAlert *alert) {
#ifdef NAXUI_MACOS_TEST_CONTROL
    if (getenv("NAXUI_MACOS_AUTO_DIALOGS")) {
        int index = g_test_alert_button;
        const char *env_index = getenv("NAXUI_MACOS_AUTO_MESSAGE_BUTTON");
        if (index < 0 && env_index && env_index[0]) index = atoi(env_index);
        if (index < 0) index = 0;
        nui_test_schedule_alert_button(alert, index);
    }
#else
    (void) alert;
#endif
}

int nu_desktop_message(int kind, const char *title, const char *message,
                       const char *buttons) {
    NSAlert *alert;
    NSString *button_text;
    NSInteger response;
    if (![NSThread isMainThread]) return -1;
    nui_prepare_app();
    alert = [[NSAlert alloc] init];
    [alert setMessageText:title ? [NSString stringWithUTF8String:title]
                                : @"NaxUI"];
    [alert setInformativeText:message ? [NSString stringWithUTF8String:message]
                                      : @""];
    if (kind == 1) {
        [alert setAlertStyle:NSAlertStyleWarning];
    } else if (kind == 2) {
        [alert setAlertStyle:NSAlertStyleCritical];
    } else {
        [alert setAlertStyle:NSAlertStyleInformational];
    }
    button_text = buttons ? [NSString stringWithUTF8String:buttons] : nil;
    if (button_text.length == 0) button_text = @"OK";
    for (NSString *button in [button_text componentsSeparatedByString:@"\n"]) {
        if (button.length > 0) [alert addButtonWithTitle:button];
    }
    if (alert.buttons.count == 0) [alert addButtonWithTitle:@"OK"];
    nui_alert_auto_choose(alert);
    response = [alert runModal];
    if (response >= NSAlertFirstButtonReturn) {
        g_desktop_message_result =
            (int) (response - NSAlertFirstButtonReturn);
    } else {
        g_desktop_message_result = -1;
    }
    return g_desktop_message_result;
}

int nu_desktop_message_result(void) {
    return g_desktop_message_result;
}

static int nui_notification_authorization(void) {
    UNUserNotificationCenter *center;
    dispatch_semaphore_t semaphore;
    if (g_notification_auth_checked) return g_notification_authorized;
    g_notification_auth_checked = 1;
    center = [UNUserNotificationCenter currentNotificationCenter];
    if (!center) {
        snprintf(g_notification_blocker, sizeof(g_notification_blocker),
                 "UNUserNotificationCenter is unavailable");
        return 0;
    }
    semaphore = dispatch_semaphore_create(0);
    [center getNotificationSettingsWithCompletionHandler:
        ^(UNNotificationSettings *settings) {
            UNAuthorizationStatus status = settings.authorizationStatus;
            if (status == UNAuthorizationStatusNotDetermined) {
                [center requestAuthorizationWithOptions:
                    (UNAuthorizationOptionAlert | UNAuthorizationOptionSound |
                     UNAuthorizationOptionBadge)
                    completionHandler:^(BOOL granted, NSError *error) {
                        g_notification_authorized = granted ? 1 : 0;
                        if (!granted) {
                            snprintf(g_notification_blocker,
                                     sizeof(g_notification_blocker),
                                     "notification authorization was not granted");
                        } else if (error) {
                            snprintf(g_notification_blocker,
                                     sizeof(g_notification_blocker),
                                     "authorization error: %s",
                                     error.localizedDescription.UTF8String);
                        }
                        dispatch_semaphore_signal(semaphore);
                    }];
            } else {
                g_notification_authorized =
                    (status == UNAuthorizationStatusAuthorized ||
                     status == UNAuthorizationStatusProvisional) ? 1 : 0;
                if (!g_notification_authorized) {
                    snprintf(g_notification_blocker,
                             sizeof(g_notification_blocker),
                             "notification authorization status=%ld",
                             (long) status);
                }
                dispatch_semaphore_signal(semaphore);
            }
        }];
    if (dispatch_semaphore_wait(
            semaphore,
            dispatch_time(DISPATCH_TIME_NOW, 2 * 1000000000LL)) != 0) {
        snprintf(g_notification_blocker, sizeof(g_notification_blocker),
                 "notification authorization timed out");
        return 0;
    }
    return g_notification_authorized;
}

int nu_desktop_notify(const char *title, const char *body) {
    NSString *bundle_id = [[NSBundle mainBundle] bundleIdentifier];
    UNUserNotificationCenter *center;
    UNMutableNotificationContent *content;
    UNNotificationRequest *request;
    dispatch_semaphore_t semaphore;
    __block int delivered = 0;
    if (bundle_id.length == 0) {
        snprintf(g_notification_blocker, sizeof(g_notification_blocker),
                 "raw executable has no CFBundleIdentifier; package as a .app "
                 "bundle with UserNotifications usage and request authorization");
        return 0;
    }
    if (!nui_notification_authorization()) return 0;
    center = [UNUserNotificationCenter currentNotificationCenter];
    if (!center) return 0;
    content = [[UNMutableNotificationContent alloc] init];
    [content setTitle:title ? [NSString stringWithUTF8String:title] : @"NaxUI"];
    [content setBody:body ? [NSString stringWithUTF8String:body] : @""];
    request = [UNNotificationRequest requestWithIdentifier:
                   [NSUUID UUID].UUIDString
                                              content:content
                                              trigger:nil];
    semaphore = dispatch_semaphore_create(0);
    [center addNotificationRequest:request
             withCompletionHandler:^(NSError *error) {
        delivered = error ? 0 : 1;
        if (error) {
            snprintf(g_notification_blocker, sizeof(g_notification_blocker),
                     "addNotificationRequest failed: %s",
                     error.localizedDescription.UTF8String);
        }
        dispatch_semaphore_signal(semaphore);
    }];
    if (dispatch_semaphore_wait(
            semaphore,
            dispatch_time(DISPATCH_TIME_NOW, 2 * 1000000000LL)) != 0) {
        snprintf(g_notification_blocker, sizeof(g_notification_blocker),
                 "addNotificationRequest timed out");
        return 0;
    }
    return delivered;
}

static UInt32 nui_carbon_keycode(int key_code) {
    if (key_code >= 'a' && key_code <= 'z') key_code -= 32;
    switch (key_code) {
        case 'A': return kVK_ANSI_A;
        case 'B': return kVK_ANSI_B;
        case 'C': return kVK_ANSI_C;
        case 'D': return kVK_ANSI_D;
        case 'E': return kVK_ANSI_E;
        case 'F': return kVK_ANSI_F;
        case 'G': return kVK_ANSI_G;
        case 'H': return kVK_ANSI_H;
        case 'I': return kVK_ANSI_I;
        case 'J': return kVK_ANSI_J;
        case 'K': return kVK_ANSI_K;
        case 'L': return kVK_ANSI_L;
        case 'M': return kVK_ANSI_M;
        case 'N': return kVK_ANSI_N;
        case 'O': return kVK_ANSI_O;
        case 'P': return kVK_ANSI_P;
        case 'Q': return kVK_ANSI_Q;
        case 'R': return kVK_ANSI_R;
        case 'S': return kVK_ANSI_S;
        case 'T': return kVK_ANSI_T;
        case 'U': return kVK_ANSI_U;
        case 'V': return kVK_ANSI_V;
        case 'W': return kVK_ANSI_W;
        case 'X': return kVK_ANSI_X;
        case 'Y': return kVK_ANSI_Y;
        case 'Z': return kVK_ANSI_Z;
        case '0': return kVK_ANSI_0;
        case '1': return kVK_ANSI_1;
        case '2': return kVK_ANSI_2;
        case '3': return kVK_ANSI_3;
        case '4': return kVK_ANSI_4;
        case '5': return kVK_ANSI_5;
        case '6': return kVK_ANSI_6;
        case '7': return kVK_ANSI_7;
        case '8': return kVK_ANSI_8;
        case '9': return kVK_ANSI_9;
        case 1000: return kVK_LeftArrow;
        case 1001: return kVK_RightArrow;
        case 1002: return kVK_UpArrow;
        case 1003: return kVK_DownArrow;
        case 1004: return kVK_Home;
        case 1005: return kVK_End;
        case 1006: return kVK_PageUp;
        case 1007: return kVK_PageDown;
        case 1008: return kVK_ForwardDelete;
        case 1009: return kVK_Escape;
        case 1010: return kVK_Tab;
        case 1011: return kVK_Return;
        case 1012: return kVK_Space;
        case 1013: return kVK_Delete;
        default:
            break;
    }
    if (key_code >= 1100 && key_code <= 1119) {
        static const UInt32 function_keys[20] = {
            kVK_F1,  kVK_F2,  kVK_F3,  kVK_F4,  kVK_F5,
            kVK_F6,  kVK_F7,  kVK_F8,  kVK_F9,  kVK_F10,
            kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15,
            kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20,
        };
        return function_keys[key_code - 1100];
    }
    return 0;
}

static OSStatus nui_hotkey_handler(EventHandlerCallRef next_handler,
                                   EventRef event, void *user_data) {
    EventHotKeyID hotkey_id;
    int window_id;
    (void) next_handler;
    (void) user_data;
    if (GetEventParameter(event, kEventParamDirectObject, typeEventHotKeyID,
                          NULL, sizeof(hotkey_id), NULL, &hotkey_id) == noErr) {
        window_id = nui_focused_window_id();
        if (window_id >= 0)
            nui_event_push_desktop(window_id, (int) hotkey_id.id, 2);
    }
    return noErr;
}

static void nui_install_hotkey_handler(void) {
    EventTypeSpec type;
    if (g_hotkey_handler_installed) return;
    nui_prepare_app();
    type.eventClass = kEventClassKeyboard;
    type.eventKind = kEventHotKeyPressed;
    InstallApplicationEventHandler(nui_hotkey_handler, 1, &type, NULL,
                                   &g_hotkey_handler_ref);
    g_hotkey_handler_installed = 1;
}

int nu_desktop_hotkey_register(int primary, int ctrl, int alt, int shift,
                               int command, int key_code, int token) {
    EventHotKeyID hotkey_id;
    EventHotKeyRef ref = NULL;
    UInt32 modifiers = 0;
    UInt32 keycode;
    OSStatus status;
    int i;
    int slot = -1;
    if (token <= 0) return 0;
    keycode = nui_carbon_keycode(key_code);
    if (keycode == 0) return 0;
    for (i = 0; i < NU_DESKTOP_HOTKEY_MAX; i++) {
        if (g_hotkeys[i].used && g_hotkeys[i].token == token) {
            UnregisterEventHotKey(g_hotkeys[i].ref);
            g_hotkeys[i].used = 0;
        }
        if (!g_hotkeys[i].used && slot < 0) slot = i;
    }
    if (slot < 0) return 0;
    nui_install_hotkey_handler();
    if (primary || command) modifiers |= cmdKey;
    if (ctrl) modifiers |= controlKey;
    if (alt) modifiers |= optionKey;
    if (shift) modifiers |= shiftKey;
    hotkey_id.signature = 'NaxD';
    hotkey_id.id = (UInt32) token;
    status = RegisterEventHotKey(keycode, modifiers, hotkey_id,
                                 GetApplicationEventTarget(), 0, &ref);
    if (status != noErr || !ref) return 0;
    g_hotkeys[slot].ref = ref;
    g_hotkeys[slot].token = token;
    g_hotkeys[slot].used = 1;
    return 1;
}

int nu_desktop_hotkey_unregister(int token) {
    int i;
    for (i = 0; i < NU_DESKTOP_HOTKEY_MAX; i++) {
        if (g_hotkeys[i].used && g_hotkeys[i].token == token) {
            UnregisterEventHotKey(g_hotkeys[i].ref);
            g_hotkeys[i].ref = NULL;
            g_hotkeys[i].used = 0;
            return 1;
        }
    }
    return 0;
}

int nu_desktop_hotkey_count(void) {
    int i;
    int count = 0;
    for (i = 0; i < NU_DESKTOP_HOTKEY_MAX; i++) {
        if (g_hotkeys[i].used) count++;
    }
    return count;
}

static void nui_refresh_backing_scale(NSWindow *window) {
    int window_id = nui_window_id_for_window(window);
    NaxUIWindowContext *ctx;
    int scale;
    NSRect bounds;
    if (window_id < 0) return;
    ctx = nui_window_context(window_id);
    if (!ctx.used || !ctx.window || !ctx.view) return;
    if (!nu_select_window(window_id)) return;
    scale = (int) lround(ctx.window.backingScaleFactor);
    if (scale < 1) scale = 1;
    if (scale == ctx->pixel_scale) return;
    ctx->pixel_scale = scale;
    if (g_glyph_atlas) {
        nui_atlas_shutdown();
        if (!nui_atlas_init() && g_mtl_ready)
            nui_metal_fail("no-glyph-atlas");
    }
    bounds = ctx.view.bounds;
    if (nui_surface_alloc(&ctx->back, (int) lround(NSWidth(bounds)),
                          (int) lround(NSHeight(bounds)), ctx->pixel_scale)) {
        nu_select_window(window_id);
        nui_clip_reset();
        nui_event_push_redraw(window_id);
    }
}

static int nui_content_width(void) {
    return g_view ? (int) lround(NSWidth(g_view.bounds)) : 0;
}

static int nui_content_height(void) {
    return g_view ? (int) lround(NSHeight(g_view.bounds)) : 0;
}

static void nui_handle_key_event(NSEvent *event, int window_id) {
    NSUInteger flags = event.modifierFlags;
    int command = (flags & NSEventModifierFlagCommand) ? 1 : 0;
    int control = (flags & NSEventModifierFlagControl) ? 1 : 0;
    unsigned short code = event.keyCode;
    NSString *characters;
    if (window_id < 0) return;
    nu_select_window(window_id);
    nui_key_token_clear(window_id, code);

    if (command || control) {
        NSString *plain = [event.charactersIgnoringModifiers lowercaseString];
        if ([plain isEqualToString:@"a"]) {
            nui_event_push_key_down(event, window_id, code, 1010);
            return;
        }
        if ([plain isEqualToString:@"c"]) {
            nui_event_push_key_down(event, window_id, code, 1020);
            return;
        }
        if ([plain isEqualToString:@"x"]) {
            nui_event_push_key_down(event, window_id, code, 1021);
            return;
        }
        if ([plain isEqualToString:@"v"]) {
            nui_event_push_key_down(event, window_id, code, 1022);
            return;
        }
    }

    switch (code) {
        case 51:
            nui_event_push_key_down(event, window_id, code, 8);
            return;
        case 48:
            nui_event_push_key_down(event, window_id, code, 9);
            return;
        case 49:
            nui_event_push_key_down(event, window_id, code, 32);
            break;
        case 36:
        case 76:
            nui_event_push_key_down(event, window_id, code, 13);
            return;
        case 53:
            if (g_preedit_active) {
                nui_clear_preedit();
#ifdef NAXUI_MACOS_TEST_CONTROL
                nui_test_emit_ime_state("cancel", nil);
#endif
                return;
            }
            nui_event_push_key_down(event, window_id, code, 27);
            return;
        case 117:
            nui_event_push_key_down(event, window_id, code, 1007);
            return;
        case 123:
            nui_event_push_key_down(event, window_id, code, 1001);
            return;
        case 124:
            nui_event_push_key_down(event, window_id, code, 1002);
            return;
        case 115:
            nui_event_push_key_down(event, window_id, code, 1003);
            return;
        case 119:
            nui_event_push_key_down(event, window_id, code, 1004);
            return;
        case 126:
            nui_event_push_key_down(event, window_id, code, 1005);
            return;
        case 125:
            nui_event_push_key_down(event, window_id, code, 1006);
            return;
        case 116:
            nui_event_push_key_down(event, window_id, code, 1008);
            return;
        case 121:
            nui_event_push_key_down(event, window_id, code, 1009);
            return;
        default:
            break;
    }

    characters = event.characters;
    if (characters.length == 0) return;
    if (command || control) return;
    const char *utf8 = characters.UTF8String;
    if (!utf8 || !utf8[0]) return;
    nui_event_push_text(window_id, utf8);
}

static void nui_handle_key_up_event(NSEvent *event, int window_id) {
    if (window_id < 0) return;
    nu_select_window(window_id);
    nui_event_push_key_up(event, window_id, event.keyCode);
}

static void nui_window_teardown(int id) {
    NaxUIWindowContext *ctx;
    int i;
    if (id < 0 || id >= NU_MAX_WINDOWS) return;
    ctx = g_windows[id];
    if (!ctx || !ctx.used) return;
    nu_select_window(id);
    nui_clip_reset();
    if (ctx.view && ctx.view.inputContext) {
        [ctx.view.inputContext deactivate];
        [ctx.view.inputContext discardMarkedText];
    }
    nui_metal_window_shutdown(ctx);
    if (ctx.window) {
        [ctx.window setDelegate:nil];
        [ctx.window orderOut:nil];
        [ctx.window close];
    }
    ctx.window = nil;
    ctx.view = nil;
    ctx.delegate = nil;
    ctx.used = NO;
    ctx->pixel_scale = 0;
    ctx->frame_text_signature = 0;
    ctx->present_frames = 0;
    ctx->metal_frames = 0;
    ctx->present_backend = NU_PRESENT_UNKNOWN;
    ctx->present_reason[0] = 0;
    ctx->title[0] = 0;
    ctx->back.logical_width = 0;
    ctx->back.logical_height = 0;
    ctx->back.scale = 0;
    nui_surface_free(&ctx->back);
    free(ctx->a11y_json);
    ctx->a11y_json = NULL;
    ctx->a11y_json_capacity = 0;
    ctx.a11yChildren = nil;
    ctx.a11yRootLabel = nil;
    ctx.a11yRootHint = nil;
    ctx.a11yLiveNodes = @[];
    ctx.a11yLayoutHash = 0;
    ctx.a11yFocusedElement = nil;
    ctx.a11yFocusPath = nil;
    ctx.a11yFocusEditable = NO;
    ctx->preedit_active = 0;
    ctx->preedit_text[0] = 0;
    ctx->preedit_caret = 0;
    ctx->preedit_caret_utf16 = 0;
    ctx->preedit_utf16_len = 0;
    ctx->spot_x = 0;
    ctx->spot_y = 0;
    ctx->spot_set = 0;
    atomic_store(&ctx->pending_mode, -1);
    memset(g_key_tokens[id], 0, sizeof(g_key_tokens[id]));
    if (g_active_window == id) g_active_window = -1;
    if (g_active_window < 0) {
        for (i = 0; i < NU_MAX_WINDOWS; i++) {
            NaxUIWindowContext *other = g_windows[i];
            if (other && other.used) {
                g_active_window = i;
                break;
            }
        }
    }
}

int nu_window_open(int id, int width, int height, const char *title) {
    NSString *window_title;
    NSRect content_rect;
    NSWindowStyleMask style;
    NaxUIWindowContext *ctx;
    NSWindow *window;
    NaxUIView *view;
    int metal_ready;
    int scale;
    NSRect frame;
    NSRect visible;
    CGFloat columns;
    CGFloat column;
    CGFloat gap;
    CGFloat margin;
    CGFloat row;
    CGFloat start_x;
    CGFloat total_width;
    CGFloat x;
    CGFloat y;

    if (id < 0 || id >= NU_MAX_WINDOWS) {
        fprintf(stderr, "[NaxUI] window id %d is outside [0,%d]\n", id,
                NU_MAX_WINDOWS - 1);
        return 0;
    }
    if (width < 1) width = 480;
    if (height < 1) height = 620;
    nui_prepare_app();
    if (g_windows[id] && g_windows[id].used) nui_window_teardown(id);

    content_rect = NSMakeRect(0, 0, width, height);
    style = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
            NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable;
    window_title = [NSString stringWithUTF8String:title ? title : "NaxUI"];
    if (!window_title) window_title = @"NaxUI";

    view = [[NaxUIView alloc] initWithFrame:content_rect];
    [view setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    window = [[NaxUIWindow alloc] initWithContentRect:content_rect
                                            styleMask:style
                                              backing:NSBackingStoreBuffered
                                                defer:NO];
    if (!window) {
        return 0;
    }
    [window setTitle:window_title];
    [window setReleasedWhenClosed:NO];
    [window setRestorable:NO];
    [window setBackgroundColor:[NSColor blackColor]];
    [window setContentMinSize:NSMakeSize(240, 200)];
    [window setContentView:view];
    [window setContentSize:NSMakeSize(width, height)];
    [window setDelegate:g_delegate];
    [window setAcceptsMouseMovedEvents:YES];
    [view updateTrackingAreas];

    ctx = nui_window_context(id);
    atomic_init(&ctx->pending_mode, -1);
    ctx.window = window;
    ctx.view = view;
    ctx.delegate = g_delegate;
    ctx.windowId = id;
    ctx.used = YES;
    g_active_window = id;
    ctx->title[0] = 0;
    snprintf(ctx->title, sizeof(ctx->title), "%s",
             window_title.UTF8String ? window_title.UTF8String : "NaxUI");
    scale = (int) lround(window.backingScaleFactor);
    if (scale < 1) scale = 1;
    ctx->pixel_scale = scale;
    if (!nui_surface_alloc(&ctx->back, width, height, scale)) {
        nui_window_teardown(id);
        return 0;
    }

    [window center];
    visible = window.screen ? window.screen.visibleFrame
                            : [NSScreen mainScreen].visibleFrame;
    frame = window.frame;
    gap = 24.0;
    margin = 24.0;
    columns = 2.0;
    if (NSWidth(visible) < frame.size.width * 2.0 + gap + margin * 2.0)
        columns = 1.0;
    total_width = columns * frame.size.width + (columns - 1.0) * gap;
    start_x = visible.origin.x + (NSWidth(visible) - total_width) / 2.0;
    if (start_x < visible.origin.x + margin)
        start_x = visible.origin.x + margin;
    column = (CGFloat) (id % (int) columns);
    row = (CGFloat) (id / (int) columns);
    x = start_x + column * (frame.size.width + gap);
    y = NSMaxY(visible) - margin - (row + 1.0) * frame.size.height - row * gap;
    if (x > NSMaxX(visible) - margin - frame.size.width)
        x = NSMaxX(visible) - margin - frame.size.width;
    if (x < visible.origin.x + margin)
        x = visible.origin.x + margin;
    if (y < visible.origin.y + margin)
        y = visible.origin.y + margin;
    if (y + frame.size.height > NSMaxY(visible) - margin)
        y = NSMaxY(visible) - margin - frame.size.height;
    frame.origin.x = x;
    frame.origin.y = y;
    [window setFrame:frame display:NO];

    metal_ready = nui_metal_init();
    if (metal_ready && !nui_metal_window_init(ctx)) {
        metal_ready = 0;
    }
    g_snapshot = 0;
    nui_clip_reset();
    [window makeKeyAndOrderFront:nil];
    [g_app activateIgnoringOtherApps:YES];
    [window makeFirstResponder:view];

    printf("[NaxUI] macOS Cocoa present-candidates=metal,coregraphics "
           "candidate=%s reason=%s window-id=%d window-count=%d\n",
           metal_ready ? "metal" : "coregraphics",
           g_present_reason[0] ? g_present_reason : "-", id,
           nu_window_count());
    printf("[NaxUI] macOS window id=%d cocoa-window=%ld title=%s "
           "content=%dx%d scale=%d\n",
           id, (long) window.windowNumber, ctx->title, nui_content_width(),
           nui_content_height(), ctx->pixel_scale);
    fflush(stdout);
    if (!g_launch_events_pumped && nu_window_count() == 1) {
        g_launch_events_pumped = 1;
        nui_pump_events();
    }
    if (g_deep_link_queue && g_deep_link_queue.count > 0 &&
        g_deep_link_first_view_taken && nu_window_count() == 1) {
        nui_event_push_lifecycle(NU_EVENT_OPEN_URL, id);
    }
    if (g_open_file_count > 0 && nu_window_count() == 1) {
        nui_event_push_lifecycle(NU_EVENT_OPEN_FILE, id);
    }
    if (g_activate_pending && nu_window_count() == 1) {
        nui_event_push_lifecycle(NU_EVENT_ACTIVATE, id);
    }
    nui_test_init();
    return 1;
}

int nu_open(int width, int height, const char *title) {
    return nu_window_open(0, width, height, title);
}

int nu_window_close(int id) {
    NaxUIWindowContext *ctx;
    if (id < 0 || id >= NU_MAX_WINDOWS) return 0;
    ctx = g_windows[id];
    if (!ctx || !ctx.used) return 0;
    nui_window_teardown(id);
    return 1;
}

int nu_window_focus(int id) {
    NaxUIWindowContext *ctx;
    if (id < 0 || id >= NU_MAX_WINDOWS) return 0;
    ctx = g_windows[id];
    if (!ctx || !ctx.used || !ctx.window) return 0;
    g_active_window = id;
    [ctx.window makeKeyAndOrderFront:nil];
    if (ctx.view) [ctx.window makeFirstResponder:ctx.view];
    [g_app activateIgnoringOtherApps:YES];
    return 1;
}

int nu_window_count(void) {
    int count = 0;
    for (int i = 0; i < NU_MAX_WINDOWS; i++) {
        NaxUIWindowContext *ctx = g_windows[i];
        if (ctx && ctx.used) count++;
    }
    return count;
}

int nu_window_exists(int id) {
    NaxUIWindowContext *ctx;
    if (id < 0 || id >= NU_MAX_WINDOWS) return 0;
    ctx = g_windows[id];
    return ctx && ctx.used ? 1 : 0;
}

int nu_select_window(int id) {
    NaxUIWindowContext *ctx;
    if (id < 0 || id >= NU_MAX_WINDOWS) return 0;
    ctx = g_windows[id];
    if (!ctx || !ctx.used) return 0;
    g_active_window = id;
    return 1;
}

const char *nu_window_title(int id) {
    NaxUIWindowContext *ctx;
    if (id < 0 || id >= NU_MAX_WINDOWS) return "";
    ctx = g_windows[id];
    if (!ctx || !ctx.used) return "";
    return ctx->title;
}

int nu_window_width(int id) {
    NaxUIWindowContext *ctx;
    if (id < 0 || id >= NU_MAX_WINDOWS) return 0;
    ctx = g_windows[id];
    if (!ctx || !ctx.used || !ctx.view) return 0;
    return (int) lround(NSWidth(ctx.view.bounds));
}

int nu_window_height(int id) {
    NaxUIWindowContext *ctx;
    if (id < 0 || id >= NU_MAX_WINDOWS) return 0;
    ctx = g_windows[id];
    if (!ctx || !ctx.used || !ctx.view) return 0;
    return (int) lround(NSHeight(ctx.view.bounds));
}

static NaxUIWindowContext *nui_live_window_context(int id) {
    NaxUIWindowContext *ctx;
    if (id < 0 || id >= NU_MAX_WINDOWS) return NULL;
    ctx = g_windows[id];
    if (!ctx || !ctx.used || !ctx.window) return NULL;
    return ctx;
}

static NSScreen *nui_primary_screen(void) {
    NSArray<NSScreen *> *screens = [NSScreen screens];
    if (screens.count > 0) return screens[0];
    return [NSScreen mainScreen];
}

static int nui_window_is_fullscreen(NSWindow *window) {
    return window && (window.styleMask & NSWindowStyleMaskFullScreen) ? 1 : 0;
}

int nu_window_set_mode(int id, int mode) {
    NaxUIWindowContext *ctx = nui_live_window_context(id);
    NSWindow *window;
    if (!ctx) return 0;
    window = ctx.window;
    nu_select_window(id);
    if (mode == NU_WINDOW_MODE_RESTORED) {
        if (nui_window_is_fullscreen(window)) {
            [window toggleFullScreen:nil];
            return 1;
        }
        if (window.isMiniaturized) {
            // deminiaturize: completes asynchronously; report the requested
            // state until windowDidDeminiaturize: clears the pending mode.
            atomic_store(&ctx->pending_mode, NU_WINDOW_MODE_RESTORED);
            [window deminiaturize:nil];
        } else {
            atomic_store(&ctx->pending_mode, -1);
        }
        // AppKit reports isZoomed=1 for a borderless window even when its
        // geometry is restored. Zooming it out would change a restored frame.
        if (nu_window_borderless(id) == 0 && window.isZoomed)
            [window zoom:nil];
        return 1;
    }
    if (mode == NU_WINDOW_MODE_MAXIMIZED) {
        if (nui_window_is_fullscreen(window)) {
            fprintf(stderr,
                    "[NaxUI] macOS cannot maximize window id=%d while it is "
                    "fullscreen; restore it first\n",
                    id);
            return 0;
        }
        if (nu_window_borderless(id) == 1) {
            fprintf(stderr,
                    "[NaxUI] macOS cannot maximize borderless window id=%d\n",
                    id);
            return 0;
        }
        if (window.isMiniaturized) [window deminiaturize:nil];
        if (!window.isZoomed) [window zoom:nil];
        return 1;
    }
    if (mode == NU_WINDOW_MODE_MINIMIZED) {
        if (nui_window_is_fullscreen(window)) {
            fprintf(stderr,
                    "[NaxUI] macOS cannot minimize window id=%d while it is "
                    "fullscreen; restore it first\n",
                    id);
            return 0;
        }
        if (window.isMiniaturized) {
            atomic_store(&ctx->pending_mode, -1);
            return 1;
        }
        // miniaturize: succeeds immediately at the window-server level but
        // isMiniaturized can stay stale for hundreds of milliseconds. Publish
        // the requested mode until windowDidMiniaturize: clears it.
        atomic_store(&ctx->pending_mode, NU_WINDOW_MODE_MINIMIZED);
        [window miniaturize:nil];
        return 1;
    }
    if (mode == NU_WINDOW_MODE_FULLSCREEN) {
        if (nui_window_is_fullscreen(window)) return 1;
        if (nu_window_borderless(id) == 1) {
            fprintf(stderr,
                    "[NaxUI] macOS cannot enter fullscreen from borderless "
                    "window id=%d; enable the standard frame first\n",
                    id);
            return 0;
        }
        if (window.isMiniaturized) [window deminiaturize:nil];
        if (window.isZoomed) [window zoom:nil];
        [window toggleFullScreen:nil];
        return 1;
    }
    fprintf(stderr, "[NaxUI] macOS unknown window mode %d for id=%d\n", mode,
            id);
    return 0;
}

int nu_window_mode(int id) {
    NaxUIWindowContext *ctx = nui_live_window_context(id);
    NSWindow *window;
    int pending;
    if (!ctx) return -1;
    window = ctx.window;
    if (nui_window_is_fullscreen(window)) return NU_WINDOW_MODE_FULLSCREEN;
    pending = atomic_load(&ctx->pending_mode);
    if (pending == NU_WINDOW_MODE_MINIMIZED) return NU_WINDOW_MODE_MINIMIZED;
    if (pending == NU_WINDOW_MODE_RESTORED) return NU_WINDOW_MODE_RESTORED;
    if (window.isMiniaturized) return NU_WINDOW_MODE_MINIMIZED;
    // AppKit reports isZoomed=1 for a borderless NSWindow even though it has
    // no standard frame to maximize into. Borderless (and not fullscreen or
    // minimized) is always restored; explicit maximize/fullscreen remain
    // fail-closed in nu_window_set_mode.
    if ((window.styleMask & NSWindowStyleMaskTitled) == 0)
        return NU_WINDOW_MODE_RESTORED;
    if (window.isZoomed) return NU_WINDOW_MODE_MAXIMIZED;
    return NU_WINDOW_MODE_RESTORED;
}

int nu_window_set_position(int id, int x, int y) {
    NaxUIWindowContext *ctx = nui_live_window_context(id);
    NSScreen *screen;
    NSRect frame;
    NSRect screen_frame;
    if (!ctx) return 0;
    if (nui_window_is_fullscreen(ctx.window)) {
        fprintf(stderr,
                "[NaxUI] macOS cannot move window id=%d while it is "
                "fullscreen\n",
                id);
        return 0;
    }
    screen = nui_primary_screen();
    if (!screen) return 0;
    frame = ctx.window.frame;
    screen_frame = screen.frame;
    [ctx.window setFrameOrigin:NSMakePoint(
        screen_frame.origin.x + (CGFloat) x,
        screen_frame.origin.y + screen_frame.size.height -
            (CGFloat) y - frame.size.height)];
    return 1;
}

int nu_window_position_known(int id) {
    return nui_live_window_context(id) ? 1 : 0;
}

int nu_window_position_x(int id) {
    NaxUIWindowContext *ctx = nui_live_window_context(id);
    NSScreen *screen;
    NSRect frame;
    NSRect screen_frame;
    if (!ctx) return 0;
    screen = nui_primary_screen();
    if (!screen) return 0;
    frame = ctx.window.frame;
    screen_frame = screen.frame;
    return (int) lround(frame.origin.x - screen_frame.origin.x);
}

int nu_window_position_y(int id) {
    NaxUIWindowContext *ctx = nui_live_window_context(id);
    NSScreen *screen;
    NSRect frame;
    NSRect screen_frame;
    if (!ctx) return 0;
    screen = nui_primary_screen();
    if (!screen) return 0;
    frame = ctx.window.frame;
    screen_frame = screen.frame;
    return (int) lround(screen_frame.origin.y + screen_frame.size.height -
                        (frame.origin.y + frame.size.height));
}

int nu_window_set_borderless(int id, int borderless) {
    NaxUIWindowContext *ctx = nui_live_window_context(id);
    NSWindow *window;
    BOOL want;
    NSWindowStyleMask style;
    NSSize content_size;
    NSRect old_frame;
    CGFloat top;
    NSRect new_frame;
    if (!ctx) return 0;
    window = ctx.window;
    want = borderless ? YES : NO;
    if (nui_window_is_fullscreen(window)) {
        fprintf(stderr,
                "[NaxUI] macOS cannot change borderless state for window id=%d "
                "while it is fullscreen\n",
                id);
        return 0;
    }
    if ((window.styleMask & NSWindowStyleMaskTitled) == 0) {
        if (want) return 1;
    } else if (!want) {
        return 1;
    }
    if (window.isZoomed) [window zoom:nil];
    content_size = window.contentView.frame.size;
    old_frame = window.frame;
    top = old_frame.origin.y + old_frame.size.height;
    if (want) {
        style = NSWindowStyleMaskBorderless;
    } else {
        style = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable;
    }
    [window setStyleMask:style];
    [window setContentSize:content_size];
    new_frame = window.frame;
    [window setFrame:NSMakeRect(old_frame.origin.x, top - new_frame.size.height,
                                new_frame.size.width, new_frame.size.height)
             display:YES];
    // Changing styleMask can drop key status. NaxUIWindow allows key/main
    // status for borderless windows, so re-key and restore the responder.
    [window makeKeyAndOrderFront:nil];
    if (ctx.view) [window makeFirstResponder:ctx.view];
    [g_app activateIgnoringOtherApps:YES];
    return 1;
}

int nu_window_borderless(int id) {
    NaxUIWindowContext *ctx = nui_live_window_context(id);
    if (!ctx) return -1;
    return (ctx.window.styleMask & NSWindowStyleMaskTitled) == 0 ? 1 : 0;
}

typedef struct {
    int x;
    int y;
    int width;
    int height;
    int work_x;
    int work_y;
    int work_width;
    int work_height;
    int scale_milli;
    int primary;
} nui_monitor_snapshot_t;

static NSScreen *nui_screen_at_index(int index) {
    NSArray<NSScreen *> *screens = [NSScreen screens];
    if (index < 0 || index >= (int) screens.count) return nil;
    return screens[index];
}

static int nui_monitor_snapshot(int index, nui_monitor_snapshot_t *out) {
    NSScreen *screen;
    NSScreen *primary;
    NSRect frame;
    NSRect visible;
    if (!out) return 0;
    screen = nui_screen_at_index(index);
    primary = nui_primary_screen();
    if (!screen || !primary) return 0;
    frame = screen.frame;
    visible = screen.visibleFrame;
    out->x = (int) lround(frame.origin.x - primary.frame.origin.x);
    out->y = (int) lround(primary.frame.origin.y + primary.frame.size.height -
                          (frame.origin.y + frame.size.height));
    out->width = (int) lround(frame.size.width);
    out->height = (int) lround(frame.size.height);
    out->work_x = (int) lround(visible.origin.x - primary.frame.origin.x);
    out->work_y = (int) lround(primary.frame.origin.y +
                               primary.frame.size.height -
                               (visible.origin.y + visible.size.height));
    out->work_width = (int) lround(visible.size.width);
    out->work_height = (int) lround(visible.size.height);
    if (out->work_width <= 0 || out->work_height <= 0) {
        out->work_x = out->x;
        out->work_y = out->y;
        out->work_width = out->width;
        out->work_height = out->height;
    }
    out->scale_milli = (int) lround(screen.backingScaleFactor * 1000.0);
    if (out->scale_milli <= 0) out->scale_milli = 1000;
    out->primary = index == 0 ? 1 : 0;
    return 1;
}

int nu_monitor_count(void) {
    int count = (int) [NSScreen screens].count;
    if (count < 0) return 0;
    if (count > NU_MONITOR_MAX) count = NU_MONITOR_MAX;
    return count;
}

int nu_monitor_primary(void) {
    return nu_monitor_count() > 0 ? 0 : -1;
}

int nu_monitor_x(int index) {
    nui_monitor_snapshot_t info;
    return nui_monitor_snapshot(index, &info) ? info.x : 0;
}

int nu_monitor_y(int index) {
    nui_monitor_snapshot_t info;
    return nui_monitor_snapshot(index, &info) ? info.y : 0;
}

int nu_monitor_width(int index) {
    nui_monitor_snapshot_t info;
    return nui_monitor_snapshot(index, &info) ? info.width : 0;
}

int nu_monitor_height(int index) {
    nui_monitor_snapshot_t info;
    return nui_monitor_snapshot(index, &info) ? info.height : 0;
}

int nu_monitor_work_x(int index) {
    nui_monitor_snapshot_t info;
    return nui_monitor_snapshot(index, &info) ? info.work_x : 0;
}

int nu_monitor_work_y(int index) {
    nui_monitor_snapshot_t info;
    return nui_monitor_snapshot(index, &info) ? info.work_y : 0;
}

int nu_monitor_work_width(int index) {
    nui_monitor_snapshot_t info;
    return nui_monitor_snapshot(index, &info) ? info.work_width : 0;
}

int nu_monitor_work_height(int index) {
    nui_monitor_snapshot_t info;
    return nui_monitor_snapshot(index, &info) ? info.work_height : 0;
}

int nu_monitor_scale_milli(int index) {
    nui_monitor_snapshot_t info;
    return nui_monitor_snapshot(index, &info) ? info.scale_milli : 0;
}

int nu_window_monitor(int id) {
    NaxUIWindowContext *ctx = nui_live_window_context(id);
    NSScreen *screen;
    int index;
    if (!ctx) return -1;
    screen = ctx.window.screen ?: nui_primary_screen();
    if (!screen) return nu_monitor_primary();
    for (index = 0; index < nu_monitor_count(); index++) {
        if (nui_screen_at_index(index) == screen) return index;
    }
    return nu_monitor_primary();
}

int nu_window_scale_milli(int id) {
    NaxUIWindowContext *ctx = nui_live_window_context(id);
    CGFloat scale;
    if (!ctx) return 0;
    scale = ctx.window.backingScaleFactor;
    if (scale <= 0.0) return 0;
    return (int) lround(scale * 1000.0);
}

int nu_event_window(void) { return g_current.window_id; }

void nu_quit(void) {
    for (int i = 0; i < NU_MAX_WINDOWS; i++) {
        if (g_windows[i] && g_windows[i].used) nui_window_teardown(i);
    }
    g_active_window = -1;
    g_queue_head = 0;
    g_queue_tail = 0;
    g_queue_count = 0;
    nui_event_clear(&g_current);
}

int nu_snapshot_begin(int width, int height) {
    if (width < 1 || height < 1) return 0;
    nui_clip_reset();
    g_snapshot = 1;
    if (!nui_surface_alloc(&g_snap, width, height, 1)) {
        g_snapshot = 0;
        return 0;
    }
    return 1;
}

int nu_snapshot_end(const char *path) {
    int status;
    if (!g_snapshot || !g_snap.ctx) return 1;
    nui_rasterize_background(&g_snap);
    status = nui_write_png(g_snap.ctx, path) ? 0 : 1;
    nui_clip_reset();
    nui_surface_free(&g_snap);
    g_snapshot = 0;
    nui_clip_reset();
    return status;
}

void nu_clear(int width, int height, int rgb) {
    nu_surface_t *surface = nui_active_surface();
    nui_clear_text_commands();
    if (!surface) return;
    if (width > 0 && height > 0 &&
        (surface->logical_width != width || surface->logical_height != height)) {
        if (!nui_surface_alloc(surface, width, height,
                               g_snapshot ? 1 : g_pixel_scale)) {
            return;
        }
    }
    if (!surface->ctx) return;
    surface->background.color = rgb;
    surface->background.count = 0;
    surface->background_pending = YES;
    surface->background.signature = nui_hash_mix(1469598103934665603ULL, &rgb, sizeof(rgb));
    surface->background_signature_valid = YES;
    nui_clip_reset();
}

void nu_rect(int x, int y, int width, int height, int rgb, int alpha,
             int radius) {
    nu_surface_t *surface = nui_active_surface();
    if (!surface || !surface->ctx || width <= 0 || height <= 0 || alpha <= 0)
        return;
    if (radius > width / 2) radius = width / 2;
    if (radius > height / 2) radius = height / 2;
    nu_background_rect_t rect = {CGRectMake(x, y, width, height),
                                  nui_current_clip(), rgb, alpha, radius};
    if (surface->background_pending) {
        nu_background_t *background = &surface->background;
        if (background->count == background->capacity &&
            background->capacity < NU_BACKGROUND_RECT_MAX) {
            int capacity = background->capacity ? background->capacity * 2 : 32;
            nu_background_rect_t *rects =
                realloc(background->rects, (size_t)capacity * sizeof(*rects));
            if (rects) {
                background->rects = rects;
                background->capacity = capacity;
            }
        }
        if (background->count < background->capacity) {
            int command[] = {x, y, width, height, rgb, alpha, radius};
            background->signature = nui_hash_mix(background->signature, command, sizeof(command));
            background->signature = nui_hash_mix(background->signature, &rect.clip, sizeof(rect.clip));
            background->rects[background->count++] = rect;
            return;
        }
    }
    nui_begin_raster_draw(surface);
    nui_draw_background_rect(surface->ctx, rect);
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
    nui_begin_raster_draw(surface);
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
    nui_begin_raster_draw(surface);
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

static int nui_queue_text(int x, int y, const char *text, int size, int bold,
                          int italic, int rgb, int alpha) {
    nu_surface_t *surface = nui_active_surface();
    nu_text_command_t *command;
    CGRect clip;
    size_t length;
    if (!surface || !surface->ctx || !text || !text[0] || alpha <= 0) return 0;
    clip = nui_current_clip();
    if (g_snapshot || g_transform_depth > 0 || !g_glyph_atlas || !g_mtl_ready ||
        g_mtl_failed || g_text_frame_software) {
        nui_draw_text_on_surface(surface, x, y, text, size, bold, italic,
                                 rgb, alpha, clip);
        return 1;
    }
    length = strlen(text);
    if (g_text_command_count >= NU_TEXT_COMMAND_MAX ||
        length >= NU_TEXT_BYTES_MAX) {
        nui_flush_text_commands_software();
        g_text_frame_software = 1;
        nui_draw_text_on_surface(&g_back, x, y, text, size, bold, italic,
                                 rgb, alpha, clip);
        return 1;
    }
    command = &g_text_commands[g_text_command_count];
    command->line = nui_make_colored_line(text, size, bold, italic, rgb, alpha,
                                           &command->ascent);
    if (!command->line) {
        nui_flush_text_commands_software();
        g_text_frame_software = 1;
        return 1;
    }
    command->x = x;
    command->y = y;
    command->size = size;
    command->bold = bold ? 1 : 0;
    command->italic = italic ? 1 : 0;
    command->rgb = rgb;
    command->alpha = alpha;
    command->clip_x = (int) floor(clip.origin.x);
    command->clip_y = (int) floor(clip.origin.y);
    command->clip_w = (int) ceil(clip.size.width);
    command->clip_h = (int) ceil(clip.size.height);
#ifdef NAXUI_MACOS_TEST_CONTROL
    nui_hash_text_command(command, text, length);
#endif
    g_text_command_count++;
    return 1;
}

void nu_text(int x, int y, const char *text, int size, int bold, int rgb,
             int alpha) {
    nui_queue_text(x, y, text, size, bold, 0, rgb, alpha);
}

int nu_text_styled(int x, int y, const char *text, int size, int bold,
                   int italic, int rgb, int alpha) {
    return nui_queue_text(x, y, text, size, bold, italic, rgb, alpha);
}

void nu_flush_text(void) {
    if (g_snapshot || g_text_command_count == 0) return;
    nui_flush_text_commands_software();
    g_text_frame_software = 1;
}

static CGImageRef nui_load_image(const char *path) {
    CFURLRef url;
    CGImageSourceRef source;
    CGImageRef image;
    int slot;
    if (!path || !path[0] || strlen(path) >= NU_IMAGE_PATH) return NULL;
    for (int i = 0; i < g_image_count; ++i) {
        if (strcmp(g_image_paths[i], path) == 0) return g_images[i];
    }
    url = CFURLCreateFromFileSystemRepresentation(
        kCFAllocatorDefault, (const UInt8 *) path, (CFIndex) strlen(path),
        false);
    if (!url) return NULL;
    source = CGImageSourceCreateWithURL(url, NULL);
    CFRelease(url);
    if (!source) return NULL;
    image = CGImageSourceCreateImageAtIndex(source, 0, NULL);
    CFRelease(source);
    if (!image) return NULL;
    if (g_image_count < NU_IMAGE_CACHE) {
        slot = g_image_count++;
    } else {
        slot = g_image_next;
        g_image_next = (g_image_next + 1) % NU_IMAGE_CACHE;
        CGImageRelease(g_images[slot]);
    }
    snprintf(g_image_paths[slot], sizeof(g_image_paths[slot]), "%s", path);
    g_images[slot] = image;
    return image;
}

int nu_image(int x, int y, int width, int height, const char *path,
             int opacity) {
    nu_surface_t *surface = nui_active_surface();
    CGImageRef image;
    if (!surface || !surface->ctx || width <= 0 || height <= 0 || opacity <= 0)
        return 0;
    image = nui_load_image(path);
    if (!image) return 0;
    nui_begin_raster_draw(surface);
    nui_clip_begin(surface->ctx);
    CGContextSetAlpha(surface->ctx, (CGFloat) opacity / 255.0);
    CGContextSetInterpolationQuality(surface->ctx, kCGInterpolationHigh);
    CGContextTranslateCTM(surface->ctx, x, y + height);
    CGContextScaleCTM(surface->ctx, 1, -1);
    CGContextDrawImage(surface->ctx, CGRectMake(0, 0, width, height), image);
    CGContextRestoreGState(surface->ctx);
    return 1;
}

static char *nui_svg_skip_space(char *p) {
    while (*p == ' ' || *p == '\t' || *p == '\r') p++;
    return p;
}

static int nui_svg_read_number(char **cursor, CGFloat *value) {
    char *end = NULL;
    double parsed;
    if (!cursor || !*cursor || !value) return 0;
    *cursor = nui_svg_skip_space(*cursor);
    parsed = strtod(*cursor, &end);
    if (end == *cursor || !isfinite(parsed)) return 0;
    *value = (CGFloat) parsed;
    *cursor = end;
    return 1;
}

static CGMutablePathRef nui_svg_parse_path(char *line) {
    CGMutablePathRef path = CGPathCreateMutable();
    char *p = line;
    if (!path) return NULL;
    p = nui_svg_skip_space(p);
    if (*p == 'D') p++;
    p = nui_svg_skip_space(p);
    while (*p) {
        char command = *p++;
        CGFloat values[6];
        int needed = 0;
        if (command == 'Z' || command == 'z') {
            CGPathCloseSubpath(path);
            p = nui_svg_skip_space(p);
            continue;
        }
        if (command == 'M' || command == 'L') {
            needed = 2;
        } else if (command == 'C') {
            needed = 6;
        } else if (command == 'Q') {
            needed = 4;
        } else {
            CGPathRelease(path);
            return NULL;
        }
        for (int i = 0; i < needed; i++) {
            if (!nui_svg_read_number(&p, &values[i])) {
                CGPathRelease(path);
                return NULL;
            }
        }
        if (command == 'M') {
            CGPathMoveToPoint(path, NULL, values[0], values[1]);
        } else if (command == 'L') {
            CGPathAddLineToPoint(path, NULL, values[0], values[1]);
        } else if (command == 'C') {
            CGPathAddCurveToPoint(path, NULL, values[0], values[1],
                                  values[2], values[3], values[4], values[5]);
        } else if (command == 'Q') {
            CGPathAddQuadCurveToPoint(path, NULL, values[0], values[1],
                                      values[2], values[3]);
        }
        p = nui_svg_skip_space(p);
    }
    return path;
}

int nu_svg(int x, int y, int width, int height, const char *commands,
           int opacity) {
    nu_surface_t *surface = nui_active_surface();
    char *copy = NULL;
    char *save = NULL;
    char *line;
    float view_x = 0.0f;
    float view_y = 0.0f;
    float view_w = 0.0f;
    float view_h = 0.0f;
    int header_ok = 0;
    int fill_on = 0;
    int stroke_on = 0;
    int fill_r = 0;
    int fill_g = 0;
    int fill_b = 0;
    int fill_a = 0;
    int stroke_r = 0;
    int stroke_g = 0;
    int stroke_b = 0;
    int stroke_a = 0;
    float stroke_width = 1.0f;
    CGFloat scale;
    CGFloat fit_x;
    CGFloat fit_y;
    if (!surface || !surface->ctx || !commands || width <= 0 || height <= 0 ||
        opacity <= 0) {
        return 0;
    }
    copy = strdup(commands);
    if (!copy) return 0;
    line = strtok_r(copy, "\n", &save);
    if (!line || sscanf(line, "NAXSVG 1 %f %f %f %f", &view_x, &view_y,
                        &view_w, &view_h) != 4 || !isfinite(view_w) ||
        !isfinite(view_h) || view_w <= 0.0f || view_h <= 0.0f) {
        free(copy);
        return 0;
    }
    header_ok = 1;
    scale = fmin((CGFloat) width / (CGFloat) view_w,
                 (CGFloat) height / (CGFloat) view_h);
    if (!isfinite(scale) || scale <= 0.0) {
        free(copy);
        return 0;
    }
    fit_x = ((CGFloat) width - (CGFloat) view_w * scale) * 0.5;
    fit_y = ((CGFloat) height - (CGFloat) view_h * scale) * 0.5;

    nui_begin_raster_draw(surface);
    CGContextSaveGState(surface->ctx);
    CGContextClipToRect(surface->ctx, CGRectMake(x, y, width, height));
    CGContextSetAlpha(surface->ctx, (CGFloat) opacity / 255.0);
    CGContextSetLineCap(surface->ctx, kCGLineCapButt);
    CGContextSetLineJoin(surface->ctx, kCGLineJoinMiter);
    CGContextTranslateCTM(surface->ctx, (CGFloat) x + fit_x,
                          (CGFloat) y + fit_y);
    CGContextScaleCTM(surface->ctx, scale, scale);
    CGContextTranslateCTM(surface->ctx, -(CGFloat) view_x,
                          -(CGFloat) view_y);

    line = strtok_r(NULL, "\n", &save);
    while (line) {
        if (strncmp(line, "FILL ", 5) == 0) {
            sscanf(line, "FILL %d %d %d %d %d", &fill_on, &fill_r, &fill_g,
                   &fill_b, &fill_a);
        } else if (strncmp(line, "STROKE ", 7) == 0) {
            sscanf(line, "STROKE %d %d %d %d %d", &stroke_on, &stroke_r,
                   &stroke_g, &stroke_b, &stroke_a);
        } else if (strncmp(line, "WIDTH ", 6) == 0) {
            sscanf(line, "WIDTH %f", &stroke_width);
        } else if (strncmp(line, "D ", 2) == 0) {
            CGMutablePathRef path = nui_svg_parse_path(line);
            if (!path) {
                CGContextRestoreGState(surface->ctx);
                free(copy);
                return 0;
            }
            if (fill_on) {
                CGContextSetRGBFillColor(surface->ctx,
                    (CGFloat) fill_r / 255.0, (CGFloat) fill_g / 255.0,
                    (CGFloat) fill_b / 255.0, (CGFloat) fill_a / 255.0);
                CGContextAddPath(surface->ctx, path);
                CGContextFillPath(surface->ctx);
            }
            if (stroke_on && stroke_width > 0.0f) {
                CGContextSetRGBStrokeColor(surface->ctx,
                    (CGFloat) stroke_r / 255.0, (CGFloat) stroke_g / 255.0,
                    (CGFloat) stroke_b / 255.0,
                    (CGFloat) stroke_a / 255.0);
                CGContextSetLineWidth(surface->ctx, stroke_width);
                CGContextAddPath(surface->ctx, path);
                CGContextStrokePath(surface->ctx);
            }
            CGPathRelease(path);
        }
        line = strtok_r(NULL, "\n", &save);
    }
    CGContextRestoreGState(surface->ctx);
    free(copy);
    return header_ok;
}

// Core splits text on '\n' before wrapping, but CTLine has no line-break
// awareness: measuring a multi-line string as one CTLine reports the sum of
// every line as a single width and inflates the intrinsic width used by
// layout. Measure line by line and keep the widest one.
static int nui_measure_segment(const char *segment, int size, int bold,
                               int italic, int selector) {
    CTLineRef line;
    CGFloat ascent = 0;
    CGFloat descent = 0;
    CGFloat leading = 0;
    double width;
    if (!segment || !segment[0] || size <= 0) return 0;
    line = nui_make_line(segment, size, bold, italic, &ascent);
    if (!line) return 0;
    width = CTLineGetTypographicBounds(line, &ascent, &descent, &leading);
    CFRelease(line);
    if (selector == 1) return (int) ceil(ascent);
    if (selector == 2) return (int) ceil(descent);
    if (width < 0) return 0;
    return (int) ceil(width);
}

static int nui_measure_text_lines(const char *text, int size, int bold,
                                  int italic, int selector) {
    char buffer[NU_TEXT_BYTES_MAX];
    const char *cursor;
    int best = -1;
    if (!text || !text[0] || size <= 0) return 0;
    if (!strchr(text, '\n'))
        return nui_measure_segment(text, size, bold, italic, selector);
    cursor = text;
    for (;;) {
        const char *break_at = strchr(cursor, '\n');
        size_t length = break_at ? (size_t)(break_at - cursor) : strlen(cursor);
        int value;
        if (length > 0 && cursor[length - 1] == '\r') length--;
        if (length >= sizeof(buffer)) length = sizeof(buffer) - 1;
        memcpy(buffer, cursor, length);
        buffer[length] = '\0';
        value = nui_measure_segment(buffer, size, bold, italic, selector);
        if (value > best) best = value;
        if (!break_at) break;
        cursor = break_at + 1;
    }
    return best < 0 ? 0 : best;
}

int nu_measure_text(const char *text, int size, int bold) {
    return nui_measure_text_lines(text, size, bold, 0, 0);
}

// The cap box is a property of the font, not of the string: selector 3 is the
// height of an uppercase stem and selector 4 is the distance from the line-box
// top the renderer draws from down to the top of that stem. Both are rounded,
// so the cap box a caller centres stays on whole pixels.
static int nui_cap_metric(int size, int weight, int selector) {
    int key;
    int index;
    CTFontRef font;
    CGFloat ascent;
    CGFloat cap;
    int height;
    int offset;
    if (size < 1 || size > 256) return -1;
    if (weight <= 0) weight = 400;
    key = size * 1000 + weight;
    for (index = 0; index < g_cap_count; index++)
        if (g_cap_keys[index] == key)
            return selector == 3 ? g_cap_heights[index] : g_cap_offsets[index];
    font = nui_font_for(size, weight, 0);
    if (!font) return -1;
    // The renderer drops the glyphs at line-box top plus the CTLine ascent, so
    // the offset has to be measured against that ascent and not against the
    // font ascent: the two differ by a fraction of a pixel, and that fraction
    // is what decides which row the ink starts in.
    ascent = 0;
    {
        CTLineRef probe = nui_make_line("H", size, weight, 0, &ascent);
        if (probe) CFRelease(probe);
    }
    if (ascent <= 0) ascent = CTFontGetAscent(font);
    cap = CTFontGetCapHeight(font);
    if (ascent <= 0 || cap <= 0) return -1;
    height = (int) lround(cap);
    offset = (int) lround(ascent - cap);
    if (height < 1 || offset < 0) return -1;
    if (g_cap_count < NU_CAP_CACHE) {
        g_cap_keys[g_cap_count] = key;
        g_cap_heights[g_cap_count] = height;
        g_cap_offsets[g_cap_count] = offset;
        g_cap_count++;
    }
    return selector == 3 ? height : offset;
}

int nu_measure_text_metric(const char *text, int size, int bold, int selector) {
    if (selector == 0) return nu_measure_text(text, size, bold);
    // Answer the cap selectors before the empty-text guard below: they accept
    // any string because the shape of the glyph does not change the font.
    if (selector == 3 || selector == 4) return nui_cap_metric(size, bold, selector);
    if (selector != 1 && selector != 2) return -1;
    if (!text || !text[0] || size <= 0) return -1;
    return nui_measure_text_lines(text, size, bold, 0, selector);
}

int nu_measure_text_styled(const char *text, int size, int bold, int italic,
                           int selector) {
    if (selector != 0 && selector != 1 && selector != 2) return -1;
    if (!text || !text[0] || size <= 0) return selector == 0 ? 0 : -1;
    return nui_measure_text_lines(text, size, bold, italic, selector);
}

void nu_push_clip(int x, int y, int width, int height) {
    CGRect next;
    CGRect add;
    CGPoint quad[4];
    CGAffineTransform transform = g_local_transform;
    if (g_clip_depth >= NU_CLIP_MAX) return;
    next = nui_current_clip();
    add = CGRectMake(x, y, width, height);
    next = CGRectIntersection(next, add);
    if (CGRectIsNull(next)) next = CGRectMake(0, 0, 0, 0);
    quad[0] = CGPointApplyAffineTransform(
        CGPointMake(CGRectGetMinX(add), CGRectGetMinY(add)), transform);
    quad[1] = CGPointApplyAffineTransform(
        CGPointMake(CGRectGetMaxX(add), CGRectGetMinY(add)), transform);
    quad[2] = CGPointApplyAffineTransform(
        CGPointMake(CGRectGetMaxX(add), CGRectGetMaxY(add)), transform);
    quad[3] = CGPointApplyAffineTransform(
        CGPointMake(CGRectGetMinX(add), CGRectGetMaxY(add)), transform);
    g_clip_quad[g_clip_depth][0] = quad[0];
    g_clip_quad[g_clip_depth][1] = quad[1];
    g_clip_quad[g_clip_depth][2] = quad[2];
    g_clip_quad[g_clip_depth][3] = quad[3];
    g_clip[g_clip_depth] = next;
    g_clip_depth++;
}

void nu_pop_clip(void) {
    if (g_clip_depth > 0) g_clip_depth--;
}

void nu_push_transform(int center_x, int center_y, int translate_x, int translate_y,
                       int scale_milli, int rotate_milli) {
    nu_surface_t *surface = nui_active_surface();
    CGAffineTransform local;
    double scale = scale_milli / 1000.0;
    double radians = rotate_milli / 1000.0 * M_PI / 180.0;
    double cosine;
    double sine;
    if (!surface || !surface->ctx || g_transform_depth >= NU_CLIP_MAX) return;
    if (!isfinite(scale) || scale <= 0.0) scale = 1.0;
    if (!isfinite(radians)) radians = 0.0;
    cosine = cos(radians);
    sine = sin(radians);
    local.a = cosine * scale;
    local.b = sine * scale;
    local.c = -sine * scale;
    local.d = cosine * scale;
    local.tx = center_x + translate_x -
               (local.a * center_x + local.c * center_y);
    local.ty = center_y + translate_y -
               (local.b * center_x + local.d * center_y);
    g_local_stack[g_transform_depth] = g_local_transform;
    g_local_transform = CGAffineTransformConcat(g_local_transform, local);
    g_local_inverse = CGAffineTransformInvert(g_local_transform);
    g_transform_depth++;
    CGContextSaveGState(surface->ctx);
    CGContextConcatCTM(surface->ctx, local);
}

void nu_pop_transform(void) {
    nu_surface_t *surface = nui_active_surface();
    if (g_transform_depth <= 0 || !surface || !surface->ctx) return;
    CGContextRestoreGState(surface->ctx);
    g_transform_depth--;
    g_local_transform = g_local_stack[g_transform_depth];
    g_local_inverse = CGAffineTransformInvert(g_local_transform);
}

void nu_push_affine(int a, int b, int c, int d, int tx, int ty) {
    nu_surface_t *surface = nui_active_surface();
    CGAffineTransform local;
    if (!surface || !surface->ctx || g_transform_depth >= NU_CLIP_MAX) return;
    local.a = a / 1000000.0;
    local.b = b / 1000000.0;
    local.c = c / 1000000.0;
    local.d = d / 1000000.0;
    local.tx = tx / 1000000.0;
    local.ty = ty / 1000000.0;
    if (!isfinite(local.a) || !isfinite(local.b) ||
        !isfinite(local.c) || !isfinite(local.d) ||
        !isfinite(local.tx) || !isfinite(local.ty)) return;
    g_local_stack[g_transform_depth] = g_local_transform;
    g_local_transform = CGAffineTransformConcat(g_local_transform, local);
    g_local_inverse = CGAffineTransformInvert(g_local_transform);
    g_transform_depth++;
    CGContextSaveGState(surface->ctx);
    CGContextConcatCTM(surface->ctx, local);
}

void nu_pop_affine(void) {
    nu_pop_transform();
}

int nu_transform_supported(void) {
    return 1;
}

void nu_present(void) {
    if (g_snapshot || !g_window || !g_view) return;
    @autoreleasepool {
        nui_publish_frame();
    }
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
    nui_single_instance_pump();
    if (g_queue_count == 0) nui_pump_events();
    if (g_queue_count == 0) {
        // Apply queued input before serving state queries from the smoke tools.
        nui_test_pump();
        nui_pump_events();
    }
    if (g_queue_count == 0) return 0;
    g_current = g_queue[g_queue_head];
    g_queue_head = (g_queue_head + 1) % NU_EVENT_QUEUE;
    g_queue_count--;
    return g_current.code;
}

void nu_post_wake(void) {
    if (!g_app) return;
    @autoreleasepool {
        NSEvent *event = [NSEvent otherEventWithType:NSEventTypeApplicationDefined
            location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:0
            context:nil subtype:0x4e55 data1:0 data2:0];
        if (event) [g_app postEvent:event atStart:NO];
    }
}

int nu_wait_idle(int timeout_ms) {
    if (!g_app) return 0;
    @autoreleasepool {
        if (nui_single_instance_pump() > 0) return 1;
        if (g_queue_count == 0) {
            NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout_ms / 1000.0];
            NSEvent *event = [g_app nextEventMatchingMask:NSEventMaskAny
                untilDate:deadline inMode:NSDefaultRunLoopMode dequeue:YES];
            if (!event) {
#ifdef NAXUI_MACOS_TEST_CONTROL
                // The smoke tools append to a regular file.
                if (g_control) return 1;
#endif
                return g_queue_count == 0 ? 2 : 1;
            }
            if (event.type != NSEventTypeApplicationDefined || event.subtype != 0x4e55) {
                [g_app sendEvent:event];
            }
        }
        nui_pump_events();
    }
    return 1;
}

int nu_event_x(void) { return g_current.x; }
int nu_event_y(void) { return g_current.y; }
int nu_event_width(void) { return g_current.width; }
int nu_event_height(void) { return g_current.height; }
int nu_event_key(void) { return g_current.key; }
int nu_event_scroll(void) { return g_current.scroll; }
int nu_event_scroll_x(void) { return g_current.scroll_x; }
int nu_event_shift(void) { return g_current.shift; }
int nu_event_ctrl(void) { return g_current.ctrl; }
int nu_event_alt(void) { return g_current.alt; }
int nu_event_meta(void) { return g_current.meta; }
int nu_event_repeat(void) { return g_current.repeat; }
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
    NaxUIWindowContext *ctx = nui_active_context();
    if (!json) return;
    if (ctx->a11y_json && strcmp(ctx->a11y_json, json) == 0) return;
    size_t size = strlen(json) + 1;
    if (size > ctx->a11y_json_capacity) {
        char *buffer = realloc(ctx->a11y_json, size);
        if (!buffer) return;
        ctx->a11y_json = buffer;
        ctx->a11y_json_capacity = size;
    }
    memcpy(ctx->a11y_json, json, size);
    {
        BOOL layout_changed = NO;
        BOOL focus_changed = nui_a11y_rebuild(&layout_changed);
        if (g_view) {
            id target = ctx.a11yFocusedElement ?: g_view;
            if (layout_changed) {
                NSDictionary *info = ctx.a11yFocusedElement
                    ? @{NSAccessibilityUIElementsKey:
                            @[ctx.a11yFocusedElement]}
                    : nil;
                NSAccessibilityPostNotificationWithUserInfo(
                    target, NSAccessibilityLayoutChangedNotification, info);
            }
            if (focus_changed) {
                NSAccessibilityPostNotification(
                    target,
                    NSAccessibilityFocusedUIElementChangedNotification);
            } else if (ctx.a11yFocusedElement) {
                NSAccessibilityPostNotification(
                    ctx.a11yFocusedElement,
                    NSAccessibilityValueChangedNotification);
                if (nui_a11y_should_announce_value_change(
                        ctx.a11yFocusedElement)) {
                    NSAccessibilityPostNotification(
                        ctx.a11yFocusedElement,
                        NSAccessibilityFocusedUIElementChangedNotification);
                }
            }
        }
    }
}

static NSAccessibilityElement *nui_a11y_find_element(NSArray *elements,
                                                      NSString *path) {
    NSUInteger i;
    for (i = 0; i < elements.count; i++) {
        id child = elements[i];
        id<NSAccessibility> element;
        NSString *identifier;
        if (![child conformsToProtocol:@protocol(NSAccessibility)]) continue;
        element = child;
        identifier = [element accessibilityIdentifier];
        if (identifier.length > 0 && [identifier isEqualToString:path]) {
            return (NSAccessibilityElement *) child;
        }
        {
            NSArray *nested = [element accessibilityChildren];
            NSAccessibilityElement *found =
                nui_a11y_find_element(nested ? nested : @[], path);
            if (found) return found;
        }
    }
    return nil;
}

static BOOL nui_a11y_should_announce_value_change(id element) {
    NSString *role;
    if (![element isKindOfClass:[NaxA11yElement class]]) return NO;
    role = [(NSAccessibilityElement *)element accessibilityRole];
    if ([role isEqualToString:NSAccessibilityTextFieldRole] ||
        [role isEqualToString:NSAccessibilityTextAreaRole]) {
        return NO;
    }
    return ((NaxA11yElement *)element).naxValueRelevant;
}

static void nui_a11y_clear_focused_element(NaxUIWindowContext *ctx) {
    NSAccessibilityElement *previous;
    BOOL had_focus;
    if (!ctx) return;
    previous = ctx.a11yFocusedElement;
    had_focus = previous != nil || ctx.a11yFocusPath.length > 0;
    if (previous) previous.accessibilityFocused = NO;
    ctx.a11yFocusedElement = nil;
    ctx.a11yFocusPath = nil;
    ctx.a11yFocusEditable = NO;
    if (had_focus) {
        if (g_view) {
            NSAccessibilityPostNotification(
                g_view, NSAccessibilityFocusedUIElementChangedNotification);
        }
    }
}

static NSUInteger nui_utf16_length_for_utf8_bytes(NSString *value, int bytes) {
    const char *utf8;
    size_t length;
    NSString *prefix;
    if (!value) return 0;
    if (bytes < 0) bytes = 0;
    utf8 = value.UTF8String;
    length = utf8 ? strlen(utf8) : 0;
    if ((size_t) bytes > length) bytes = (int) length;
    prefix = utf8 ? [[NSString alloc] initWithBytes:utf8
                                             length:(NSUInteger) bytes
                                           encoding:NSUTF8StringEncoding]
                  : nil;
    if (prefix) return prefix.length;
    return value.length;
}

void nu_set_a11y_selection(const char *path, int byte_anchor, int byte_caret,
                           int active) {
    NSAccessibilityElement *element;
    NSAccessibilityElement *previous;
    id raw_value;
    NSString *value;
    NSString *role;
    NSString *focus_path;
    NaxUIWindowContext *ctx;
    NSUInteger anchor_index;
    NSUInteger caret_index;
    NSUInteger start;
    NSUInteger end;
    ctx = nui_active_context();
    if (!path || !path[0] || !active) {
        nui_a11y_clear_focused_element(ctx);
        return;
    }
    focus_path = [NSString stringWithUTF8String:path];
    element = nui_a11y_find_element(g_a11y_children ? g_a11y_children : @[],
                                    focus_path);
    if (!element) {
        nui_a11y_clear_focused_element(ctx);
        return;
    }
    previous = ctx.a11yFocusedElement;
    if (![ctx.a11yFocusPath isEqualToString:focus_path] ||
        previous != element) {
        if (previous && previous != element) {
            previous.accessibilityFocused = NO;
        }
        element.accessibilityFocused = YES;
        ctx.a11yFocusPath = focus_path;
        ctx.a11yFocusedElement = element;
        role = element.accessibilityRole;
        ctx.a11yFocusEditable =
            [role isEqualToString:NSAccessibilityTextFieldRole] ||
            [role isEqualToString:NSAccessibilityTextAreaRole];
        NSAccessibilityPostNotification(
            element, NSAccessibilityFocusedUIElementChangedNotification);
    } else {
        element.accessibilityFocused = YES;
    }
    role = element.accessibilityRole;
    if (![role isEqualToString:NSAccessibilityTextFieldRole] &&
        ![role isEqualToString:NSAccessibilityTextAreaRole]) {
        return;
    }
    raw_value = element.accessibilityValue;
    if (![raw_value isKindOfClass:[NSString class]]) return;
    value = (NSString *) raw_value;
    anchor_index = nui_utf16_length_for_utf8_bytes(value, byte_anchor);
    caret_index = nui_utf16_length_for_utf8_bytes(value, byte_caret);
    start = MIN(anchor_index, caret_index);
    end = MAX(anchor_index, caret_index);
    element.accessibilitySelectedTextRange =
        NSMakeRange(start, end - start);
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
        int window_id = nui_focused_window_id();
        if (value.length > 0 && window_id >= 0)
            nui_event_push_paste(window_id, value.UTF8String);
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
    nu_desktop_clear_tray();
    for (int i = 0; i < NU_MAX_WINDOWS; i++) {
        if (g_windows[i] && g_windows[i].used) nui_window_teardown(i);
    }
    g_active_window = -1;
    nui_metal_shutdown();
    nui_surface_free(&g_snap);
    g_snapshot = 0;
    nui_clip_reset();
    g_queue_head = 0;
    g_queue_tail = 0;
    g_queue_count = 0;
    nui_event_clear(&g_current);
    g_key_input_handled = 0;
    for (int i = 0; i < NU_LINE_CACHE; i++) {
        free(g_lines[i].text);
        if (g_lines[i].line) CFRelease(g_lines[i].line);
        free(g_color_lines[i].text);
        if (g_color_lines[i].line) CFRelease(g_color_lines[i].line);
    }
    memset(g_lines, 0, sizeof(g_lines));
    memset(g_color_lines, 0, sizeof(g_color_lines));
    for (int i = 0; i < NU_TYPESETTER_CACHE; i++)
        nui_typesetter_clear(&g_typesetters[i]);
    memset(g_wrap_widths, 0, sizeof(g_wrap_widths));
    memset(g_wrap_width_next, 0, sizeof(g_wrap_width_next));
    g_next_typesetter_id = 0;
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
    printf("SMOKE state label=%s window-id=%d content=%dx%d pixels=%dx%d scale=%d "
           "framebuffer=%016llx framehash=%016llx colors=%d render=%s "
           "present-frames=%d metal-frames=%d reason=%s\n",
           label ? label : "state", nui_active_window_id(),
           nui_content_width(), nui_content_height(),
           g_back.ctx ? (int) CGBitmapContextGetWidth(g_back.ctx) : 0,
           g_back.ctx ? (int) CGBitmapContextGetHeight(g_back.ctx) : 0,
           g_pixel_scale, nui_framebuffer_hash(), nui_frame_hash(),
           nui_framebuffer_colors(), nu_present_backend_name(),
           g_present_frames, g_metal_frames, reason);
    fflush(stdout);
}

static void nui_test_emit_windows(void) {
    int count = 0;
    for (int i = 0; i < NU_MAX_WINDOWS; i++) {
        NaxUIWindowContext *ctx = g_windows[i];
        if (!ctx || !ctx.used) continue;
        count++;
        printf("SMOKE window id=%d title=%s cocoa=%ld content=%dx%d "
               "scale=%d key=%d\n",
               i, ctx->title, (long) (ctx.window ? ctx.window.windowNumber : 0),
               ctx.view ? (int) lround(NSWidth(ctx.view.bounds)) : 0,
               ctx.view ? (int) lround(NSHeight(ctx.view.bounds)) : 0,
               ctx->pixel_scale,
               ctx.window && ctx.window.isKeyWindow ? 1 : 0);
    }
    printf("SMOKE window-count=%d\n", count);
    fflush(stdout);
}

static void nui_test_emit_a11y_node_recursive(id child, NSUInteger depth,
                                              NSUInteger index);

static NSString *nui_test_log_string(NSString *value) {
    if (!value) return @"";
    value = [value stringByReplacingOccurrencesOfString:@"\r"
                                             withString:@"\\r"];
    return [value stringByReplacingOccurrencesOfString:@"\n"
                                            withString:@"\\n"];
}

static void nui_test_emit_native_a11y(const char *tag) {
    NSArray *children = g_view ? g_view.accessibilityChildren : @[];
    NSString *root_label = nui_test_log_string(
        g_view ? g_view.accessibilityLabel : @"");
    NSString *hint = nui_test_log_string(
        g_view ? g_view.accessibilityHelp : nil);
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
        NSString *child_label =
            nui_test_log_string([element accessibilityLabel]);
        NSString *child_hint =
            nui_test_log_string([element accessibilityHelp]);
        id raw_value = [element accessibilityValue];
        NSString *value = [raw_value isKindOfClass:[NSString class]]
                              ? (NSString *) raw_value
                              : raw_value ? [raw_value description] : @"";
        value = nui_test_log_string(value);
        NSString *identifier = [element accessibilityIdentifier];
        identifier = nui_test_log_string(identifier);
        NSArray *nested = [element accessibilityChildren];
        NSRange selected_range = [element accessibilitySelectedTextRange];
        NSRect frame = [element accessibilityFrame];
        printf("SMOKE a11y-native child%lu role=%s label=%s hint=%s "
               "value=%s id=%s children=%lu sel=%lu,%lu "
               "frame=%.1f,%.1f,%.1f,%.1f\n",
               (unsigned long) i, role ? role.UTF8String : "",
               child_label ? child_label.UTF8String : "",
               child_hint ? child_hint.UTF8String : "",
               value ? value.UTF8String : "",
               identifier ? identifier.UTF8String : "",
               (unsigned long) nested.count,
               (unsigned long) selected_range.location,
               (unsigned long) selected_range.length,
               frame.origin.x, frame.origin.y, frame.size.width,
               frame.size.height);
    }
    for (i = 0; i < children.count; i++) {
        nui_test_emit_a11y_node_recursive(children[i], 1, i);
    }
    fflush(stdout);
}

static void nui_test_emit_a11y_node_recursive(id child, NSUInteger depth,
                                              NSUInteger index) {
    id<NSAccessibility> element;
    NSString *role;
    NSString *child_label;
    NSString *child_hint;
    id raw_value;
    NSString *value;
    NSString *identifier;
    NSArray *nested;
    NSRange selected_range;
    NSRect frame;
    NSUInteger i;
    if (![child conformsToProtocol:@protocol(NSAccessibility)]) return;
    element = child;
    role = [element accessibilityRole];
    child_label = nui_test_log_string([element accessibilityLabel]);
    child_hint = nui_test_log_string([element accessibilityHelp]);
    raw_value = [element accessibilityValue];
    value = [raw_value isKindOfClass:[NSString class]]
                ? (NSString *) raw_value
                : raw_value ? [raw_value description] : @"";
    value = nui_test_log_string(value);
    identifier = [element accessibilityIdentifier];
    identifier = nui_test_log_string(identifier);
    nested = [element accessibilityChildren];
    selected_range = [element accessibilitySelectedTextRange];
    frame = [element accessibilityFrame];
    printf("SMOKE a11y-native node depth=%lu index=%lu role=%s label=%s "
           "hint=%s value=%s id=%s children=%lu sel=%lu,%lu "
           "frame=%.1f,%.1f,%.1f,%.1f\n",
           (unsigned long) depth, (unsigned long) index,
           role ? role.UTF8String : "",
           child_label ? child_label.UTF8String : "",
           child_hint ? child_hint.UTF8String : "",
           value ? value.UTF8String : "",
           identifier ? identifier.UTF8String : "",
           (unsigned long) nested.count,
           (unsigned long) selected_range.location,
           (unsigned long) selected_range.length,
           frame.origin.x, frame.origin.y, frame.size.width,
           frame.size.height);
    for (i = 0; i < nested.count; i++) {
        nui_test_emit_a11y_node_recursive(nested[i], depth + 1, i);
    }
    fflush(stdout);
}

static void nui_test_post_mouse_click(int x, int y) {
    NSPoint location;
    NSEvent *down;
    NSEvent *up;
    if (!g_window) return;
    location = NSMakePoint(x, nui_content_height() - y);
    down = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown
                              location:location
                         modifierFlags:0
                             timestamp:[[NSProcessInfo processInfo] systemUptime]
                            windowNumber:g_window.windowNumber
                                 context:nil
                             eventNumber:(NSInteger) g_test_event_number++
                              clickCount:1
                                pressure:1.0];
    up = [NSEvent mouseEventWithType:NSEventTypeLeftMouseUp
                            location:location
                       modifierFlags:0
                           timestamp:[[NSProcessInfo processInfo] systemUptime]
                          windowNumber:g_window.windowNumber
                               context:nil
                           eventNumber:(NSInteger) g_test_event_number++
                            clickCount:1
                              pressure:0.0];
    // Deliver through the real view path synchronously. Posted AppKit events
    // can be observed later than the next control-file query, making state
    // assertions race with input consumption.
    [g_view mouseDown:down];
    [g_view mouseUp:up];
}

static void nui_test_post_mouse_move(int x, int y) {
    NSPoint location;
    NSEvent *event;
    if (!g_window) return;
    location = NSMakePoint(x, nui_content_height() - y);
    event = [NSEvent mouseEventWithType:NSEventTypeMouseMoved
                              location:location
                         modifierFlags:0
                             timestamp:[[NSProcessInfo processInfo] systemUptime]
                            windowNumber:g_window.windowNumber
                                 context:nil
                             eventNumber:(NSInteger) g_test_event_number++
                              clickCount:0
                                pressure:0.0];
    [g_view mouseMoved:event];
}

static void nui_test_post_mouse_down(int x, int y) {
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
    [g_view mouseDown:event];
}

static void nui_test_post_mouse_up(int x, int y) {
    NSPoint location;
    NSEvent *event;
    if (!g_window) return;
    location = NSMakePoint(x, nui_content_height() - y);
    event = [NSEvent mouseEventWithType:NSEventTypeLeftMouseUp
                              location:location
                         modifierFlags:0
                             timestamp:[[NSProcessInfo processInfo] systemUptime]
                            windowNumber:g_window.windowNumber
                                 context:nil
                             eventNumber:(NSInteger) g_test_event_number++
                              clickCount:1
                                pressure:0.0];
    [g_view mouseUp:event];
}

static void nui_test_post_mouse_drag_move(int x, int y) {
    NSPoint location;
    NSEvent *event;
    if (!g_window) return;
    location = NSMakePoint(x, nui_content_height() - y);
    event = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDragged
                              location:location
                         modifierFlags:0
                             timestamp:[[NSProcessInfo processInfo] systemUptime]
                            windowNumber:g_window.windowNumber
                                 context:nil
                             eventNumber:(NSInteger) g_test_event_number++
                              clickCount:1
                                pressure:1.0];
    [g_view mouseDragged:event];
}

static void nui_test_post_drag(int x1, int y1, int x2, int y2) {
    NSPoint start;
    NSPoint end;
    NSEvent *event;
    int steps = 8;
    int i;
    if (!g_window) return;
    start = NSMakePoint(x1, nui_content_height() - y1);
    end = NSMakePoint(x2, nui_content_height() - y2);
    event = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown
                              location:start
                         modifierFlags:0
                             timestamp:[[NSProcessInfo processInfo] systemUptime]
                            windowNumber:g_window.windowNumber
                                 context:nil
                             eventNumber:(NSInteger) g_test_event_number++
                              clickCount:1
                                pressure:1.0];
    [g_view mouseDown:event];
    for (i = 1; i <= steps; i++) {
        NSPoint point = NSMakePoint(
            start.x + (end.x - start.x) * i / steps,
            start.y + (end.y - start.y) * i / steps);
        event = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDragged
                                  location:point
                             modifierFlags:0
                                 timestamp:[[NSProcessInfo processInfo] systemUptime]
                                windowNumber:g_window.windowNumber
                                     context:nil
                                 eventNumber:(NSInteger) g_test_event_number++
                                  clickCount:1
                                    pressure:1.0];
        [g_view mouseDragged:event];
    }
    event = [NSEvent mouseEventWithType:NSEventTypeLeftMouseUp
                              location:end
                         modifierFlags:0
                             timestamp:[[NSProcessInfo processInfo] systemUptime]
                            windowNumber:g_window.windowNumber
                                 context:nil
                             eventNumber:(NSInteger) g_test_event_number++
                              clickCount:1
                                pressure:0.0];
    [g_view mouseUp:event];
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
    int window_id = nui_active_window_id();
    if (!text || !text[0]) return;
    if (window_id >= 0) nui_event_push_text(window_id, text);
}

static void nui_test_post_named_key(const char *name, int up) {
    unsigned short key_code = 0;
    NSString *characters = @"";
    NSEvent *event;
    NSUInteger modifiers = 0;
    const char *key_name = name;
    if (!g_window || !name) return;
    if (strncmp(key_name, "shift-", 6) == 0) {
        modifiers |= NSEventModifierFlagShift;
        key_name += 6;
    }
    if (strncmp(key_name, "cmd-", 4) == 0) {
        modifiers |= NSEventModifierFlagCommand;
        key_name += 4;
    }
    if (strcmp(key_name, "backspace") == 0) {
        key_code = 51;
    } else if (strcmp(key_name, "tab") == 0) {
        key_code = 48;
    } else if (strcmp(key_name, "enter") == 0) {
        key_code = 36;
    } else if (strcmp(key_name, "space") == 0) {
        key_code = 49;
    } else if (strcmp(key_name, "escape") == 0) {
        key_code = 53;
    } else if (strcmp(key_name, "delete") == 0) {
        key_code = 117;
    } else if (strcmp(key_name, "left") == 0) {
        key_code = 123;
    } else if (strcmp(key_name, "right") == 0) {
        key_code = 124;
    } else if (strcmp(key_name, "home") == 0) {
        key_code = 115;
    } else if (strcmp(key_name, "end") == 0) {
        key_code = 119;
    } else if (strcmp(key_name, "up") == 0) {
        key_code = 126;
    } else if (strcmp(key_name, "down") == 0) {
        key_code = 125;
    } else if (strcmp(key_name, "pageup") == 0) {
        key_code = 116;
    } else if (strcmp(key_name, "pagedown") == 0) {
        key_code = 121;
    } else if (strcmp(key_name, "a") == 0) {
        key_code = 0;
        characters = @"a";
    } else if (strcmp(key_name, "c") == 0) {
        key_code = 8;
        characters = @"c";
    } else if (strcmp(key_name, "v") == 0) {
        key_code = 9;
        characters = @"v";
    } else if (strcmp(key_name, "x") == 0) {
        key_code = 7;
        characters = @"x";
    } else {
        return;
    }
    event = [NSEvent keyEventWithType:up ? NSEventTypeKeyUp : NSEventTypeKeyDown
                             location:NSMakePoint(0, 0)
                        modifierFlags:modifiers
                            timestamp:[[NSProcessInfo processInfo] systemUptime]
                           windowNumber:g_window.windowNumber
                              context:nil
                           characters:characters
          charactersIgnoringModifiers:characters
                          isARepeat:NO
                            keyCode:key_code];
    if (up)
        nui_handle_key_up_event(event, nui_focused_window_id());
    else
        nui_handle_key_event(event, nui_focused_window_id());
}

static void nui_test_init(void) {
    const char *path = getenv("NAXUI_MACOS_CONTROL_FILE");
    if (g_control) return;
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
        } else if (strcmp(line, "windows") == 0 ||
                   strcmp(line, "window-list") == 0) {
            nui_test_emit_windows();
        } else if (strcmp(line, "window-count") == 0) {
            printf("SMOKE window-count=%d\n", nu_window_count());
            fflush(stdout);
        } else if (strncmp(line, "state-window ", 13) == 0) {
            int id = 0;
            char label[1024] = "state";
            sscanf(line + 13, "%d %1023[^\n]", &id, label);
            if (nu_select_window(id)) {
                nui_test_emit_state(label);
            } else {
                printf("SMOKE action=state-window id=%d found=0\n", id);
                fflush(stdout);
            }
        } else if (strncmp(line, "focus-window ", 13) == 0) {
            int id = atoi(line + 13);
            int focused = nu_window_focus(id);
            printf("SMOKE action=focus-window id=%d focused=%d key=%d\n", id,
                   focused,
                   g_windows[id] && g_windows[id].window &&
                           g_windows[id].window.isKeyWindow
                       ? 1
                       : 0);
            fflush(stdout);
        } else if (strncmp(line, "key-state ", 10) == 0) {
            int id = atoi(line + 10);
            NaxUIWindowContext *ctx =
                (id >= 0 && id < NU_MAX_WINDOWS) ? g_windows[id] : NULL;
            NSWindow *window = ctx && ctx.used ? ctx.window : nil;
            printf("SMOKE action=key-state id=%d can-key=%d key=%d "
                   "can-main=%d main=%d responder=%d\n",
                   id, window && window.canBecomeKeyWindow ? 1 : 0,
                   window && window.isKeyWindow ? 1 : 0,
                   window && window.canBecomeMainWindow ? 1 : 0,
                   window && window.isMainWindow ? 1 : 0,
                   window && ctx.view && window.firstResponder == ctx.view ? 1
                                                                         : 0);
            fflush(stdout);
        } else if (strncmp(line, "set-mode ", 9) == 0) {
            int id = 0;
            int mode = -1;
            sscanf(line + 9, "%d %d", &id, &mode);
            printf("SMOKE action=set-mode id=%d requested=%d result=%d "
                   "observed=%d\n",
                   id, mode, nu_window_set_mode(id, mode),
                   nu_window_mode(id));
            fflush(stdout);
        } else if (strncmp(line, "dump ", 5) == 0) {
            const char *path = line + 5;
            int ok = g_back.ctx ? nui_write_png(g_back.ctx, path) : 0;
            printf("SMOKE action=dump path=%s size=%dx%d status=%d\n", path,
                   g_back.ctx ? (int) CGBitmapContextGetWidth(g_back.ctx) : 0,
                   g_back.ctx ? (int) CGBitmapContextGetHeight(g_back.ctx) : 0,
                   ok);
            fflush(stdout);
        } else if (strncmp(line, "window-info ", 12) == 0) {
            int id = atoi(line + 12);
            if (nu_window_exists(id)) {
                printf("SMOKE window id=%d title=%s content=%dx%d\n", id,
                       nu_window_title(id), nu_window_width(id),
                       nu_window_height(id));
            } else {
                printf("SMOKE window id=%d found=0\n", id);
            }
            fflush(stdout);
        } else if (strncmp(line, "a11y-window ", 12) == 0) {
            int id = 0;
            char label[1024] = "state";
            sscanf(line + 12, "%d %1023[^\n]", &id, label);
            if (nu_select_window(id)) {
                printf("SMOKE a11y label=%s window-id=%d json=%s\n",
                       label, id, g_a11y_json ?: "");
            } else {
                printf("SMOKE a11y label=%s window-id=%d found=0\n",
                       label, id);
            }
            fflush(stdout);
        } else if (strncmp(line, "a11y-native-window ", 19) == 0) {
            int id = 0;
            char label[1024] = "state";
            sscanf(line + 19, "%d %1023[^\n]", &id, label);
            if (nu_select_window(id)) {
                printf("SMOKE action=a11y-native-window id=%d label=%s\n",
                       id, label);
                fflush(stdout);
                nui_test_emit_native_a11y(label);
            } else {
                printf("SMOKE action=a11y-native-window id=%d found=0\n", id);
                fflush(stdout);
            }
        } else if (strcmp(line, "a11y") == 0) {
            printf("SMOKE a11y=%s\n", g_a11y_json ?: "");
            fflush(stdout);
        } else if (strncmp(line, "a11y ", 5) == 0) {
            printf("SMOKE a11y label=%s json=%s\n", line + 5, g_a11y_json ?: "");
            fflush(stdout);
        } else if (strcmp(line, "a11y-native") == 0) {
            nui_test_emit_native_a11y("state");
        } else if (strncmp(line, "a11y-native ", 12) == 0) {
            nui_test_emit_native_a11y(line + 12);
        } else if (strncmp(line, "reduce-motion ", 14) == 0) {
            int reduced = atoi(line + 14) == 0 ? 0 : 1;
            g_test_reduce_motion = reduced;
            printf("SMOKE action=reduce-motion value=%d\n", reduced);
            fflush(stdout);
        } else if (strcmp(line, "desktop-state") == 0) {
            nui_test_emit_desktop_state();
        } else if (strcmp(line, "desktop-shell-state") == 0 ||
                   strcmp(line, "tray-state") == 0) {
            nui_test_emit_desktop_shell_state();
        } else if (strcmp(line, "pid") == 0) {
            printf("SMOKE pid=%d\n", (int) getpid());
            fflush(stdout);
        } else if (strcmp(line, "single-instance-state") == 0 ||
                   strcmp(line, "lifecycle-state") == 0) {
            nui_test_emit_lifecycle_state();
        } else if (strcmp(line, "open-file-state") == 0) {
            printf("SMOKE open-file pending=%d error=%s\n",
                   nu_desktop_open_file_pending(),
                   nu_desktop_open_file_error());
            fflush(stdout);
        } else if (strncmp(line, "handoff-open-file ", 18) == 0) {
            int result = nu_desktop_single_instance_handoff(
                NU_DESKTOP_HANDOFF_OPEN_FILE, line + 18);
            printf("SMOKE action=handoff-open-file path=%s result=%d "
                   "blocker=%s\n",
                   line + 18, result,
                   nu_desktop_single_instance_blocker());
            fflush(stdout);
        } else if (strncmp(line, "handoff-open-url ", 17) == 0) {
            int result = nu_desktop_single_instance_handoff(
                NU_DESKTOP_HANDOFF_OPEN_URL, line + 17);
            printf("SMOKE action=handoff-open-url url=%s result=%d "
                   "blocker=%s\n",
                   line + 17, result,
                   nu_desktop_single_instance_blocker());
            fflush(stdout);
        } else if (strcmp(line, "terminate") == 0 ||
                   strcmp(line, "quit-request") == 0) {
            int result = nu_desktop_quit_request();
            printf("SMOKE action=terminate result=%d guard=%d pending=%d\n",
                   result, nu_desktop_quit_guard_armed(),
                   nu_desktop_quit_pending());
            fflush(stdout);
        } else if (strcmp(line, "quit-allow") == 0) {
            int result = nu_desktop_quit_allow();
            printf("SMOKE action=quit-allow result=%d\n", result);
            fflush(stdout);
        } else if (strcmp(line, "quit-cancel") == 0) {
            int result = nu_desktop_quit_cancel_pending();
            printf("SMOKE action=quit-cancel result=%d pending=%d guard=%d\n",
                   result, nu_desktop_quit_pending(),
                   nu_desktop_quit_guard_armed());
            fflush(stdout);
        } else if (strncmp(line, "open-path ", 10) == 0) {
            if (nui_path_is_absolute(line + 10) &&
                !nui_path_has_control(line + 10)) {
                snprintf(g_test_open_path, sizeof(g_test_open_path), "%s",
                         line + 10);
                g_test_open_override = 1;
                printf("SMOKE action=open-path-override path=%s\n", line + 10);
            } else {
                printf("SMOKE action=open-path-override path=%s result=0\n",
                       line + 10);
            }
            fflush(stdout);
        } else if (strncmp(line, "save-path ", 10) == 0) {
            if (nui_path_is_absolute(line + 10) &&
                !nui_path_has_control(line + 10)) {
                snprintf(g_test_save_path, sizeof(g_test_save_path), "%s",
                         line + 10);
                g_test_save_override = 1;
                printf("SMOKE action=save-path-override path=%s\n", line + 10);
            } else {
                printf("SMOKE action=save-path-override path=%s result=0\n",
                       line + 10);
            }
            fflush(stdout);
        } else if (strncmp(line, "auto-dialog ", 12) == 0) {
            g_test_alert_button = atoi(line + 12);
            printf("SMOKE action=auto-dialog button=%d\n",
                   g_test_alert_button);
            fflush(stdout);
        } else if (strcmp(line, "dock-items") == 0) {
            nui_test_emit_dock_items();
        } else if (strcmp(line, "dock-open-menu") == 0 ||
                   strcmp(line, "dock-popup-menu") == 0) {
            int result = nui_test_popup_dock_menu();
            printf("SMOKE action=dock-open-menu source=applicationDockMenu "
                   "opened=%d\n",
                   result);
            fflush(stdout);
        } else if (strncmp(line, "relaunch", 8) == 0 &&
                   (line[8] == 0 || line[8] == ' ')) {
            char relaunch_args[NU_HANDOFF_MESSAGE_MAX];
            snprintf(relaunch_args, sizeof(relaunch_args), "%s",
                     line[8] ? line + 9 : "");
            for (char *at = relaunch_args; *at; at++) {
                if (*at == '|') *at = '\n';
            }
            int result = nu_desktop_relaunch(relaunch_args);
            printf("SMOKE action=relaunch result=%d blocker=%s\n",
                   result, nu_desktop_relaunch_blocker());
            fflush(stdout);
        } else if (strcmp(line, "deep-link-state") == 0) {
            printf("SMOKE deep-link supported=%d queued=%lu blocker=%s\n",
                   nu_desktop_deep_link_supported(),
                   (unsigned long) (g_deep_link_queue
                                        ? g_deep_link_queue.count
                                        : 0),
                   nu_desktop_deep_link_blocker());
            fflush(stdout);
        } else if (strcmp(line, "deep-link-take") == 0) {
            const char *link = nu_desktop_take_deep_link();
            printf("SMOKE deep-link take=%s\n", link);
            fflush(stdout);
        } else if (strncmp(line, "window-visible ", 15) == 0) {
            nui_test_emit_window_visibility(atoi(line + 15));
        } else if (strncmp(line, "tray-show ", 10) == 0) {
            int id = atoi(line + 10);
            int result = nu_desktop_tray_show(id);
            printf("SMOKE action=tray-show id=%d result=%d\n", id, result);
            fflush(stdout);
        } else if (strncmp(line, "tray-hide ", 10) == 0) {
            int id = atoi(line + 10);
            int result = nu_desktop_tray_hide(id);
            printf("SMOKE action=tray-hide id=%d result=%d\n", id, result);
            fflush(stdout);
        } else if (strncmp(line, "tray-focus ", 11) == 0) {
            int id = atoi(line + 11);
            int result = nu_desktop_tray_focus(id);
            printf("SMOKE action=tray-focus id=%d result=%d\n", id, result);
            fflush(stdout);
        } else if (strcmp(line, "tray-quit") == 0) {
            int result = nu_desktop_tray_quit();
            printf("SMOKE action=tray-quit result=%d\n", result);
            fflush(stdout);
        } else if (strcmp(line, "tray-open-menu") == 0) {
            const char *delay_env = getenv("NAXUI_MACOS_TEST_DELAY_MS");
            int delay_ms = delay_env && delay_env[0] ? atoi(delay_env) : 1500;
            if (g_tray_status_item && g_tray_menu) {
                nui_test_schedule_tray_cancel(delay_ms);
                printf("SMOKE action=tray-open-menu opening=1 items=%lu\n",
                       (unsigned long) g_tray_menu.numberOfItems);
                fflush(stdout);
                [g_tray_status_item.button performClick:nil];
                printf("SMOKE action=tray-open-menu closed=1\n");
            } else {
                printf("SMOKE action=tray-open-menu opening=0\n");
            }
            fflush(stdout);
        } else if (strncmp(line, "recent-note ", 12) == 0) {
            int result = nu_desktop_note_recent_document(line + 12);
            printf("SMOKE action=recent-note path=%s result=%d blocker=%s\n",
                   line + 12, result,
                   nu_desktop_recent_documents_blocker());
            fflush(stdout);
        } else if (strcmp(line, "recent-list") == 0) {
            nui_test_emit_recent_documents();
        } else if (strcmp(line, "recent-clear") == 0) {
            int result = nu_desktop_clear_recent_documents();
            printf("SMOKE action=recent-clear result=%d\n", result);
            fflush(stdout);
        } else if (strcmp(line, "start-at-login-state") == 0) {
            printf("SMOKE start-at-login supported=%d enabled=%d sm-status=%d "
                   "launch-agent-loaded=%d blocker=%s\n",
                   nu_desktop_start_at_login_supported(),
                   nu_desktop_start_at_login_enabled(),
                   nui_sm_main_service_status(),
                   nui_launch_agent_loaded(),
                   nu_desktop_start_at_login_blocker());
            fflush(stdout);
        } else if (strncmp(line, "start-at-login-set ", 19) == 0) {
            int requested = atoi(line + 19) ? 1 : 0;
            int before = nu_desktop_start_at_login_enabled();
            int result = nu_desktop_set_start_at_login(requested);
            int after = nu_desktop_start_at_login_enabled();
            printf("SMOKE action=start-at-login-set requested=%d result=%d "
                   "before=%d after=%d blocker=%s\n",
                   requested, result, before, after,
                   nu_desktop_start_at_login_blocker());
            fflush(stdout);
        } else if (strcmp(line, "notification-show") == 0) {
            int result = nu_desktop_notify(
                "NaxUI Smoke Notification",
                "This notification is intentionally fail-closed for raw binaries.");
            printf("SMOKE action=notification-show result=%d blocker=%s\n",
                   result, nu_desktop_blocker(NU_DESKTOP_SERVICE_NOTIFICATION));
            fflush(stdout);
        } else if (strcmp(line, "hotkey-count") == 0) {
            printf("SMOKE hotkey-count=%d\n", nu_desktop_hotkey_count());
            fflush(stdout);
        } else if (strncmp(line, "hotkey-unregister", 17) == 0 &&
                   (line[17] == 0 || line[17] == ' ')) {
            int token = line[17] ? atoi(line + 18) : 0;
            int removed = -1;
            if (token <= 0) token = nui_test_first_hotkey_token();
            if (token > 0) removed = nu_desktop_hotkey_unregister(token);
            printf("SMOKE action=hotkey-unregister token=%d removed=%d "
                   "count=%d\n",
                   token, removed, nu_desktop_hotkey_count());
            fflush(stdout);
        } else if (strncmp(line, "hotkey-fire", 11) == 0 &&
                   (line[11] == 0 || line[11] == ' ')) {
            int token = line[11] ? atoi(line + 12) : 0;
            if (token <= 0) token = nui_test_first_hotkey_token();
            if (token > 0) {
                int window_id = nui_focused_window_id();
                if (window_id >= 0)
                    nui_event_push_desktop(window_id, token, 2);
                printf("SMOKE action=hotkey-fire token=%d delivery=in-process-dispatch\n",
                       token);
            } else {
                printf("SMOKE action=hotkey-fire token=0 delivery=no-registration\n");
            }
            fflush(stdout);
        } else if (strncmp(line, "menu-select ", 12) == 0) {
            char *save = NULL;
            char *kind = strtok_r(line + 12, " ", &save);
            int indices[8] = {0};
            int count = 0;
            NSMenu *root = nui_test_menu_root(kind);
            NSMenuItem *item = nil;
            while (save && count < 8) {
                char *token = strtok_r(NULL, " ", &save);
                if (!token) break;
                indices[count++] = atoi(token);
            }
            item = nui_test_menu_item_at(root, indices, count);
            if (!item) {
                printf("SMOKE action=menu-select kind=%s found=0\n",
                       kind ? kind : "-");
            } else {
                int invoked = nui_test_invoke_menu_item(item);
                id represented = item.representedObject;
                printf("SMOKE action=menu-select kind=%s found=1 invoked=%d "
                       "token=%d id=%s\n",
                       kind ? kind : "-", invoked, (int) item.tag,
                       [represented isKindOfClass:[NSString class]]
                           ? ((NSString *) represented).UTF8String
                           : "-");
            }
            fflush(stdout);
        } else if (strncmp(line, "menu-id ", 8) == 0) {
            char *ident = line + 8;
            NSMenu *root = g_app ? g_app.mainMenu : nil;
            NSMenuItem *item = nui_test_find_menu_item_by_id(root,
                [NSString stringWithUTF8String:ident]);
            if (!item && g_context_menu) {
                item = nui_test_find_menu_item_by_id(g_context_menu,
                    [NSString stringWithUTF8String:ident]);
            }
            if (!item && g_tray_menu) {
                item = nui_test_find_menu_item_by_id(g_tray_menu,
                    [NSString stringWithUTF8String:ident]);
            }
            if (!item && g_dock_menu) {
                item = nui_test_find_menu_item_by_id(g_dock_menu,
                    [NSString stringWithUTF8String:ident]);
            }
            printf("SMOKE action=menu-id id=%s found=%d invoked=%d\n",
                   ident, item ? 1 : 0,
                   item ? nui_test_invoke_menu_item(item) : 0);
            fflush(stdout);
        } else if (strncmp(line, "context-show ", 13) == 0) {
            int x = 0;
            int y = 0;
            const char *delay_env = getenv("NAXUI_MACOS_TEST_DELAY_MS");
            int delay_ms = delay_env && delay_env[0] ? atoi(delay_env) : 1200;
            if (sscanf(line + 13, "%d %d", &x, &y) == 2) {
                nui_test_schedule_menu_cancel(g_context_menu, delay_ms);
                int shown = nui_desktop_show_context_menu(
                    NSMakePoint(x, y));
                printf("SMOKE action=context-show x=%d y=%d shown=%d\n",
                       x, y, shown);
                fflush(stdout);
            }
        } else if (strncmp(line, "right-click ", 12) == 0) {
            int x = 0;
            int y = 0;
            if (sscanf(line + 12, "%d %d", &x, &y) == 2) {
                nui_test_post_right_click(x, y);
                printf("SMOKE action=right-click x=%d y=%d\n", x, y);
                fflush(stdout);
            }
        } else if (strncmp(line, "dialog-open", 11) == 0 &&
                   (line[11] == 0 || line[11] == ' ')) {
            int result = nu_desktop_open_file(
                "NaxUI Smoke Open", "txt,png");
            printf("SMOKE action=dialog-open result=%d path=%s\n", result,
                   nu_desktop_last_path());
            fflush(stdout);
        } else if (strncmp(line, "dialog-save", 11) == 0 &&
                   (line[11] == 0 || line[11] == ' ')) {
            int result = nu_desktop_save_file(
                "NaxUI Smoke Save", "smoke.txt", "txt");
            printf("SMOKE action=dialog-save result=%d path=%s\n", result,
                   nu_desktop_last_path());
            fflush(stdout);
        } else if (strncmp(line, "dialog-message ", 15) == 0) {
            int kind = atoi(line + 15);
            int button = -1;
            char *cursor = line + 15;
            while (*cursor && *cursor != ' ') cursor++;
            if (*cursor == ' ') button = atoi(cursor + 1);
            g_test_alert_button = button;
            int result = nu_desktop_message(
                kind, "NaxUI Smoke Message",
                "This is a real NSAlert invoked by the control-file harness.",
                "OK\nCancel");
            printf("SMOKE action=dialog-message kind=%d result=%d\n", kind,
                   result);
            fflush(stdout);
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
                return;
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
                return;
            }
        } else if (strncmp(line, "ime-commit ", 11) == 0) {
            NSString *text = [NSString stringWithUTF8String:line + 11];
            if (g_view && text) {
                [g_view insertText:text
                  replacementRange:NSMakeRange(NSNotFound, 0)];
                printf("SMOKE action=ime-commit utf16-len=%lu\n",
                       (unsigned long) text.length);
                fflush(stdout);
                return;
            }
        } else if (strcmp(line, "ime-cancel") == 0) {
            if (g_view) {
                [g_view unmarkText];
                printf("SMOKE action=ime-cancel\n");
                fflush(stdout);
                return;
            }
        } else if (strncmp(line, "click-window ", 13) == 0) {
            int id = 0;
            int x = 0;
            int y = 0;
            if (sscanf(line + 13, "%d %d %d", &id, &x, &y) == 3 &&
                nu_select_window(id)) {
                nui_test_post_mouse_click(x, y);
                printf("SMOKE action=click-window id=%d x=%d y=%d\n", id, x,
                       y);
                fflush(stdout);
                return;
            }
        } else if (strncmp(line, "click ", 6) == 0) {
            int x = 0;
            int y = 0;
            if (sscanf(line + 6, "%d %d", &x, &y) == 2) {
                nui_test_post_mouse_click(x, y);
                printf("SMOKE action=click x=%d y=%d\n", x, y);
                fflush(stdout);
                return;
            }
        } else if (strncmp(line, "move-window ", 12) == 0) {
            int id = 0;
            int x = 0;
            int y = 0;
            if (sscanf(line + 12, "%d %d %d", &id, &x, &y) == 3 &&
                nu_select_window(id)) {
                nui_test_post_mouse_move(x, y);
                printf("SMOKE action=move-window id=%d x=%d y=%d\n", id, x,
                       y);
                fflush(stdout);
                return;
            }
        } else if (strncmp(line, "move ", 5) == 0) {
            int x = 0;
            int y = 0;
            if (sscanf(line + 5, "%d %d", &x, &y) == 2) {
                nui_test_post_mouse_move(x, y);
                printf("SMOKE action=move x=%d y=%d\n", x, y);
                fflush(stdout);
                return;
            }
        } else if (strcmp(line, "leave") == 0) {
            int window_id = nui_active_window_id();
            nui_event_push_pointer_leave(window_id);
            printf("SMOKE action=leave window-id=%d\n", window_id);
            fflush(stdout);
            return;
        } else if (strcmp(line, "blur") == 0) {
            int window_id = nui_active_window_id();
            nui_event_push_pointer_blur(window_id);
            printf("SMOKE action=blur window-id=%d\n", window_id);
            fflush(stdout);
            return;
        } else if (strncmp(line, "drag-window ", 12) == 0) {
            int id = 0;
            int x1 = 0;
            int y1 = 0;
            int x2 = 0;
            int y2 = 0;
            if (sscanf(line + 12, "%d %d %d %d %d", &id, &x1, &y1, &x2,
                       &y2) == 5 &&
                nu_select_window(id)) {
                nui_test_post_drag(x1, y1, x2, y2);
                printf("SMOKE action=drag-window id=%d x1=%d y1=%d x2=%d "
                       "y2=%d\n",
                       id, x1, y1, x2, y2);
                fflush(stdout);
                return;
            }
        } else if (strncmp(line, "drag ", 5) == 0) {
            int x1 = 0;
            int y1 = 0;
            int x2 = 0;
            int y2 = 0;
            if (sscanf(line + 5, "%d %d %d %d", &x1, &y1, &x2, &y2) == 4) {
                nui_test_post_drag(x1, y1, x2, y2);
                printf("SMOKE action=drag x1=%d y1=%d x2=%d y2=%d\n",
                       x1, y1, x2, y2);
                fflush(stdout);
                return;
            }
        } else if (strncmp(line, "down ", 5) == 0) {
            int x = 0;
            int y = 0;
            if (sscanf(line + 5, "%d %d", &x, &y) == 2) {
                nui_test_post_mouse_down(x, y);
                printf("SMOKE action=down x=%d y=%d\n", x, y);
                fflush(stdout);
                return;
            }
        } else if (strncmp(line, "up ", 3) == 0) {
            int x = 0;
            int y = 0;
            if (sscanf(line + 3, "%d %d", &x, &y) == 2) {
                nui_test_post_mouse_up(x, y);
                printf("SMOKE action=up x=%d y=%d\n", x, y);
                fflush(stdout);
                return;
            }
        } else if (strncmp(line, "dragmove ", 9) == 0) {
            int x = 0;
            int y = 0;
            if (sscanf(line + 9, "%d %d", &x, &y) == 2) {
                nui_test_post_mouse_drag_move(x, y);
                printf("SMOKE action=dragmove x=%d y=%d\n", x, y);
                fflush(stdout);
                return;
            }
        } else if (strncmp(line, "scroll-window ", 14) == 0) {
            int id = 0;
            int x = 0;
            int y = 0;
            int amount = 0;
            if (sscanf(line + 14, "%d %d %d %d", &id, &x, &y, &amount) == 4 &&
                nu_select_window(id)) {
                nui_event_push_scroll(id, x, y, amount, 0);
                printf("SMOKE action=scroll-window id=%d x=%d y=%d amount=%d\n",
                       id, x, y, amount);
                fflush(stdout);
                return;
            }
        } else if (strncmp(line, "scroll ", 7) == 0) {
            int x = 0;
            int y = 0;
            int amount = 0;
            if (sscanf(line + 7, "%d %d %d", &x, &y, &amount) == 3) {
                int window_id = nui_active_window_id();
                if (window_id >= 0)
                    nui_event_push_scroll(window_id, x, y, amount, 0);
                printf("SMOKE action=scroll x=%d y=%d amount=%d\n",
                       x, y, amount);
                fflush(stdout);
                return;
            }
        } else if (strncmp(line, "scroll-x ", 9) == 0) {
            int x = 0;
            int y = 0;
            int amount = 0;
            if (sscanf(line + 9, "%d %d %d", &x, &y, &amount) == 3) {
                int window_id = nui_active_window_id();
                if (window_id >= 0)
                    nui_event_push_scroll(window_id, x, y, 0, amount);
                printf("SMOKE action=scroll-x x=%d y=%d amount=%d\n",
                       x, y, amount);
                fflush(stdout);
                return;
            }
        } else if (strncmp(line, "type-window ", 12) == 0) {
            int id = 0;
            char *text = NULL;
            char *cursor = line + 12;
            id = atoi(cursor);
            while (*cursor && *cursor != ' ') cursor++;
            if (*cursor == ' ') text = cursor + 1;
            if (text && nu_select_window(id)) {
                nui_test_post_text(text);
                printf("SMOKE action=type-window id=%d text=%s\n", id, text);
                fflush(stdout);
                return;
            }
        } else if (strncmp(line, "type-exact-window ", 18) == 0) {
            int id = 0;
            char *text = NULL;
            char *cursor = line + 18;
            id = atoi(cursor);
            while (*cursor && *cursor != ' ') cursor++;
            if (*cursor == ' ') text = cursor + 1;
            if (text && nu_select_window(id)) {
                nui_test_post_exact_text(text);
                printf("SMOKE action=type-exact-window id=%d text=%s\n", id,
                       text);
                fflush(stdout);
                return;
            }
        } else if (strncmp(line, "key-window ", 11) == 0) {
            int id = 0;
            char *name = NULL;
            char *cursor = line + 11;
            id = atoi(cursor);
            while (*cursor && *cursor != ' ') cursor++;
            if (*cursor == ' ') name = cursor + 1;
            if (name && nu_window_focus(id)) {
                nui_test_post_named_key(name, 0);
                printf("SMOKE action=key-window id=%d name=%s\n", id, name);
                fflush(stdout);
                return;
            }
        } else if (strncmp(line, "type ", 5) == 0) {
            nui_test_post_text(line + 5);
            printf("SMOKE action=type text=%s\n", line + 5);
            fflush(stdout);
            return;
        } else if (strncmp(line, "type-exact ", 11) == 0) {
            nui_test_post_exact_text(line + 11);
            printf("SMOKE action=type-exact text=%s\n", line + 11);
            fflush(stdout);
            return;
        } else if (strncmp(line, "key ", 4) == 0) {
            nui_test_post_named_key(line + 4, 0);
            printf("SMOKE action=key name=%s\n", line + 4);
            fflush(stdout);
            return;
        } else if (strncmp(line, "key-up ", 7) == 0) {
            nui_test_post_named_key(line + 7, 1);
            printf("SMOKE action=key-up name=%s\n", line + 7);
            fflush(stdout);
            return;
        } else if (strncmp(line, "resize-window ", 14) == 0) {
            int id = 0;
            int width = 0;
            int height = 0;
            if (sscanf(line + 14, "%d %d %d", &id, &width, &height) == 3 &&
                nu_window_exists(id) && nu_select_window(id) &&
                g_windows[id].window) {
                [g_windows[id].window setContentSize:NSMakeSize(width, height)];
                printf("SMOKE action=resize-window id=%d requested=%dx%d "
                       "actual=%dx%d\n",
                       id, width, height, nui_content_width(),
                       nui_content_height());
                fflush(stdout);
                return;
            }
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
                return;
            }
        } else if (strncmp(line, "close-window ", 13) == 0) {
            int id = atoi(line + 13);
            if (id >= 0 && id < NU_MAX_WINDOWS && g_windows[id] &&
                g_windows[id].used) {
                [g_windows[id].window performClose:nil];
                printf("SMOKE action=close-window id=%d requested\n", id);
                fflush(stdout);
                return;
            }
        } else if (strcmp(line, "close") == 0) {
            if (g_window) {
                [g_window performClose:nil];
                printf("SMOKE action=close requested\n");
                fflush(stdout);
                return;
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
