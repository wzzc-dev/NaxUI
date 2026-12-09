// macOS WKWebView carrier for NaxUI.
//
// The public surface is the same C ABI in webview/webview.n.  This file owns a
// real NSApplication/NSWindow + WKWebView lifecycle and never pretends a view
// exists when WebKit or the current Aqua session cannot provide one.

#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#import <WebKit/WebKit.h>

#include "bridge.h"
#include "generated/bridge_generated.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define WV_MSG_MAX 4096
#define WV_MSG_QUEUE 32
#define WV_OUTBOUND_QUEUE 64
#define WV_DIAG_MAX 1024

typedef struct webview_s webview_t;

@class NaxUIWebViewHost;
@class NaxUIURLSchemeHandler;

@interface NaxUIWebView : WKWebView <NSDraggingDestination>
@property(nonatomic, weak) NaxUIWebViewHost *naxuiHost;
@end

static int g_probed;
static int g_runtime_ok;
static char g_diagnostic[WV_DIAG_MAX] = "WKWebView has not been probed yet.";

static void wv_set_diagnostic(NSString *text) {
    const char *utf8 = text ? text.UTF8String : "";
    snprintf(g_diagnostic, sizeof(g_diagnostic), "%s", utf8 ? utf8 : "");
}

static NSString *wv_string(const char *text) {
    if (!text) return @"";
    NSString *value = [NSString stringWithUTF8String:text];
    return value ? value : @"";
}

static void wv_probe_runtime(void) {
    if (g_probed) return;
    g_probed = 1;

    if (NSClassFromString(@"WKWebView") == nil) {
        snprintf(g_diagnostic, sizeof(g_diagnostic),
                 "WKWebView is unavailable. Link the macOS WebKit framework "
                 "and run on macOS 10.10 or newer.");
        g_runtime_ok = 0;
        return;
    }

    uint32_t display_count = 0;
    CGError error = CGGetActiveDisplayList(0, NULL, &display_count);
    if (error != kCGErrorSuccess || display_count == 0) {
        snprintf(g_diagnostic, sizeof(g_diagnostic),
                 "No active CoreGraphics display (CGError=%d, displays=%u). "
                 "Run from a logged-in Aqua desktop session, not SSH or a "
                 "headless process, then retry.",
                 (int) error, (unsigned int) display_count);
        g_runtime_ok = 0;
        return;
    }

    NSString *version = [NSProcessInfo processInfo].operatingSystemVersionString;
    snprintf(g_diagnostic, sizeof(g_diagnostic),
             "WKWebView available on macOS %s with %u active display(s); "
             "creating a window also requires main-thread AppKit and a "
             "logged-in Aqua session.",
             version ? version.UTF8String : "unknown",
             (unsigned int) display_count);
    g_runtime_ok = 1;
}

static NSString *wv_json_fragment(id value) {
    id boxed = value ? value : [NSNull null];
    NSError *error = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:@[boxed]
                                                   options:0
                                                     error:&error];
    if (!data) return [boxed description] ?: @"";
    NSString *array = [[NSString alloc] initWithData:data
                                            encoding:NSUTF8StringEncoding];
    if (array.length < 2) return @"";
    return [array substringWithRange:NSMakeRange(1, array.length - 2)];
}

static NSString *wv_json_object(id value) {
    if (!value || ![NSJSONSerialization isValidJSONObject:value]) return nil;
    NSError *error = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:value
                                                   options:0
                                                     error:&error];
    if (!data) return nil;
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

@interface NaxUIWebMessageHandler : NSObject <WKScriptMessageHandler>
@property(nonatomic, weak) NaxUIWebViewHost *owner;
@end

@interface NaxUIURLSchemeHandler : NSObject <WKURLSchemeHandler>
@property(nonatomic, weak) NaxUIWebViewHost *owner;
@property(nonatomic, copy) NSString *scheme;
@end

@interface NaxUIWebViewHost : NSObject <NSWindowDelegate, WKNavigationDelegate,
    WKUIDelegate, WKDownloadDelegate, NSURLSessionDownloadDelegate>
@property(nonatomic, strong) NSWindow *window;
@property(nonatomic, strong) NaxUIWebView *webView;
@property(nonatomic, strong) NaxUIWebMessageHandler *messageHandler;
@property(nonatomic, strong) NSMutableArray<NSString *> *outbound;
@property(nonatomic) wv_bridge *bridge;
@property(nonatomic, strong) NSMutableArray<NaxUIURLSchemeHandler *> *schemeHandlers;
@property(nonatomic, strong) NSMutableSet<NSValue *> *stoppedSchemeTasks;
@property(nonatomic, strong) NSURLSession *downloadSession;
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSURLSessionDownloadTask *> *downloadTasks;
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSString *> *downloadPathsByDownloadId;
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSString *> *downloadPathsByTask;
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSString *> *downloadIdsByTask;
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *downloadBytesByTask;
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *downloadTotalsByTask;
@property(nonatomic, strong) NSMutableSet<NSString *> *cancelledDownloads;
@property(nonatomic, strong) NSMutableSet<NSString *> *tooLargeDownloads;
@property(nonatomic, strong) NSMutableSet<NSString *> *finishedDownloads;
@property(nonatomic, strong) NSMutableDictionary<NSString *, WKDownload *> *webKitDownloads;
@property(nonatomic, strong) NSMutableDictionary<NSValue *, NSString *> *webKitDownloadIds;
@property(nonatomic, strong) NSMutableDictionary<NSValue *, NSString *> *webKitDownloadPaths;
@property(nonatomic, strong) NSMutableDictionary<NSValue *, NSNumber *> *webKitDownloadBytes;
@property(nonatomic, strong) NSMutableDictionary<NSValue *, NSNumber *> *webKitDownloadTotals;
@property(nonatomic) long long nextDownloadSeq;
@property(nonatomic, copy) NSString *diagnosticText;
@property(nonatomic) BOOL ready;
@property(nonatomic) BOOL destroyed;
@property(nonatomic) BOOL terminated;
@property(nonatomic) BOOL pageLoaded;
@property(nonatomic) BOOL bridgeReady;
@property(nonatomic) BOOL flushing;
@property(nonatomic) BOOL typedFlushing;
@property(nonatomic) BOOL failed;
@property(nonatomic) int contentWidth;
@property(nonatomic) int contentHeight;

- (BOOL)openWithTitle:(NSString *)title width:(int)width height:(int)height;
- (void)teardown;
- (void)terminateRunLoop;
- (void)setTitleText:(NSString *)title;
- (void)setContentSizeWidth:(int)width height:(int)height;
- (void)loadHTML:(NSString *)html;
- (void)navigateTo:(NSString *)url;
- (void)evaluate:(NSString *)javascript;
- (void)enqueueNativeMessage:(NSString *)message;
- (void)flushOutbound;
- (void)flushTypedOutbound;
- (void)processNativeRequests;
- (void)handleSchemeTask:(id<WKURLSchemeTask>)task scheme:(NSString *)scheme;
- (void)markSchemeTaskStopped:(id<WKURLSchemeTask>)task;
- (BOOL)schemeTaskIsStopped:(id<WKURLSchemeTask>)task;
- (void)deliverDropPaths:(NSArray<NSString *> *)paths;
- (void)pushPageMessage:(NSString *)message;
- (const char *)pollPageMessage;
- (const char *)lastEval;
- (NSString *)bridgeError;
- (void)emitEvent:(NSString *)event payload:(NSDictionary *)payload;
- (void)respondRequest:(NSString *)requestId
              result:(NSDictionary *)result;
- (void)respondError:(NSString *)requestId
                 code:(NSString *)code
              message:(NSString *)message;
- (void)openExternalURL:(NSURL *)url;
- (void)startDownloadAt:(NSString *)url
               filename:(NSString *)filename
              requestId:(NSString *)requestId;
- (void)cancelDownloadById:(NSString *)downloadId requestId:(NSString *)requestId;
- (void)startPrintPDF:(NSString *)filename requestId:(NSString *)requestId;
- (void)startPrintDialogWithRequestId:(NSString *)requestId;
- (const char *)pollHostRequest;
- (const char *)pollNativeEvent;
@end

@implementation NaxUIWebViewHost {
    char _messages[WV_MSG_QUEUE][WV_MSG_MAX];
    int _messageHead;
    int _messageTail;
    char _lastEval[WV_MSG_MAX];
    char _pollScratch[NAXUI_SCHEMA_MAX_MESSAGE_BYTES];
}

static const char *INJECT_JS_BASE =
    "window.naxui = window.naxui || {};"
    "window.naxui.post = function(s){"
    "  window.webkit.messageHandlers.naxui.postMessage(String(s));"
    "};"
    "window.naxui.receive = window.naxui.receive || function(s){"
    "  window.dispatchEvent(new CustomEvent('naxui-message',{detail:String(s)}));"
    "};";

static NSString *wv_injected_script(void) {
    static NSString *script;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        script = [NSString stringWithFormat:
            @"%s\n%s\n"
             "window.naxui._typed = window.NaxUIWebView.installClient("
             "{transport:window.naxui.post});"
             "window.naxui.request = function(m,p,o){"
             "return window.naxui._typed.request(m,p,o);};"
             "window.naxui.on = function(e,h){"
             "return window.naxui._typed.on(e,h);};"
             "window.naxui.emit = function(e,p){"
             "return window.naxui._typed.emit(e,p);};"
             "window.naxui.ready = true;",
            INJECT_JS_BASE, NAXUI_GENERATED_CLIENT_JS];
    });
    return script;
}

static void prepare_application(void) {
    static int prepared;
    if (prepared) return;
    prepared = 1;

    NSApplication *app = [NSApplication sharedApplication];
    [app setActivationPolicy:NSApplicationActivationPolicyRegular];

    NSString *app_name = [NSProcessInfo processInfo].processName;
    NSMenu *main_menu = [[NSMenu alloc] initWithTitle:@"Main"];
    NSMenuItem *app_item = [[NSMenuItem alloc] initWithTitle:app_name
                                                      action:nil
                                               keyEquivalent:@""];
    NSMenu *app_menu = [[NSMenu alloc] initWithTitle:app_name];
    NSMenuItem *quit_item = [[NSMenuItem alloc] initWithTitle:@"Quit"
                                                       action:@selector(terminate:)
                                                keyEquivalent:@"q"];
    [app_menu addItem:quit_item];
    [app_item setSubmenu:app_menu];
    [main_menu addItem:app_item];
    [app setMainMenu:main_menu];
    [app finishLaunching];
}

- (BOOL)openWithTitle:(NSString *)title width:(int)width height:(int)height {
    @autoreleasepool {
        if (![NSThread isMainThread]) {
            self.diagnosticText =
                @"WKWebView must be created on the process main thread.";
            wv_set_diagnostic(self.diagnosticText);
            return NO;
        }
        if (width < 1) width = 800;
        if (height < 1) height = 600;
        self.contentWidth = width;
        self.contentHeight = height;
        self.outbound = [NSMutableArray array];
        self.stoppedSchemeTasks = [NSMutableSet set];
        self.downloadTasks = [NSMutableDictionary dictionary];
        self.downloadPathsByDownloadId = [NSMutableDictionary dictionary];
        self.downloadPathsByTask = [NSMutableDictionary dictionary];
        self.downloadIdsByTask = [NSMutableDictionary dictionary];
        self.downloadBytesByTask = [NSMutableDictionary dictionary];
        self.downloadTotalsByTask = [NSMutableDictionary dictionary];
        self.cancelledDownloads = [NSMutableSet set];
        self.tooLargeDownloads = [NSMutableSet set];
        self.finishedDownloads = [NSMutableSet set];
        self.webKitDownloads = [NSMutableDictionary dictionary];
        self.webKitDownloadIds = [NSMutableDictionary dictionary];
        self.webKitDownloadPaths = [NSMutableDictionary dictionary];
        self.webKitDownloadBytes = [NSMutableDictionary dictionary];
        self.webKitDownloadTotals = [NSMutableDictionary dictionary];
        _messageHead = 0;
        _messageTail = 0;
        _lastEval[0] = 0;
        if (!self.bridge) {
            self.bridge = wv_bridge_new();
            wv_bridge_set_platform(self.bridge, "macos");
        }

        prepare_application();
        NSApplication *app = [NSApplication sharedApplication];
        // An unbundled CLI can report NO here even though AppKit windows work;
        // the on-screen window check below is the real fail-closed gate.
        [app setActivationPolicy:NSApplicationActivationPolicyRegular];

        WKWebViewConfiguration *configuration =
            [[WKWebViewConfiguration alloc] init];
        WKUserContentController *controller =
            configuration.userContentController;
        self.schemeHandlers = [NSMutableArray array];
        int protocol_count = wv_bridge_protocol_count(self.bridge);
        for (int i = 0; i < protocol_count; i++) {
            char scheme_utf8[64];
            if (!wv_bridge_protocol_scheme_at(self.bridge, i, scheme_utf8,
                                              sizeof(scheme_utf8))) {
                continue;
            }
            NSString *scheme = wv_string(scheme_utf8);
            if (!scheme.length) continue;
            NaxUIURLSchemeHandler *handler =
                [[NaxUIURLSchemeHandler alloc] init];
            handler.owner = self;
            handler.scheme = scheme;
            [configuration setURLSchemeHandler:handler forURLScheme:scheme];
            [self.schemeHandlers addObject:handler];
        }
        self.messageHandler = [[NaxUIWebMessageHandler alloc] init];
        self.messageHandler.owner = self;
        [controller addScriptMessageHandler:self.messageHandler name:@"naxui"];

        WKUserScript *script =
            [[WKUserScript alloc] initWithSource:wv_injected_script()
                                      injectionTime:WKUserScriptInjectionTimeAtDocumentStart
                                   forMainFrameOnly:NO];
        [controller addUserScript:script];

        NSRect content_rect = NSMakeRect(0, 0, width, height);
        self.webView = [[NaxUIWebView alloc] initWithFrame:content_rect
                                             configuration:configuration];
        if (!self.webView) {
            self.diagnosticText =
                @"WKWebView initialization returned nil. Check the WebKit "
                "framework and the current GUI session.";
            wv_set_diagnostic(self.diagnosticText);
            return NO;
        }
        self.webView.autoresizingMask =
            NSViewWidthSizable | NSViewHeightSizable;
        self.webView.navigationDelegate = self;
        self.webView.UIDelegate = self;
        self.webView.naxuiHost = self;

        NSWindowStyleMask style = NSWindowStyleMaskTitled |
                                  NSWindowStyleMaskClosable |
                                  NSWindowStyleMaskMiniaturizable |
                                  NSWindowStyleMaskResizable;
        self.window = [[NSWindow alloc] initWithContentRect:content_rect
                                                  styleMask:style
                                                    backing:NSBackingStoreBuffered
                                                      defer:NO];
        if (!self.window) {
            self.diagnosticText =
                @"NSWindow creation returned nil; no usable Aqua window "
                "server is available.";
            wv_set_diagnostic(self.diagnosticText);
            return NO;
        }
        self.window.title = title.length ? title : @"NaxUI";
        self.window.releasedWhenClosed = NO;
        self.window.restorable = NO;
        self.window.contentMinSize = NSMakeSize(240, 200);
        self.window.contentView = self.webView;
        self.window.delegate = self;
        [self.window setContentSize:NSMakeSize(width, height)];
        [self.window center];
        [self.window makeKeyAndOrderFront:nil];
        [app activateIgnoringOtherApps:YES];

        if (!self.window.isVisible || self.window.windowNumber <= 0) {
            self.diagnosticText =
                @"NSWindow was created but is not on screen. Grant the process "
                "access to the current Aqua session and ensure a display is "
                "active.";
            wv_set_diagnostic(self.diagnosticText);
            return NO;
        }

        self.ready = YES;
        NSString *version = [NSProcessInfo processInfo].operatingSystemVersionString;
        fprintf(stderr,
                "webview: webview-macos-wkwebview macOS %s window id=%ld "
                "content=%dx%d ready=1\n",
                version ? version.UTF8String : "unknown",
                (long) self.window.windowNumber, width, height);
        fflush(stderr);
        return YES;
    }
}

- (void)teardown {
    self.destroyed = YES;
    self.ready = NO;
    self.terminated = YES;
    [self.downloadSession invalidateAndCancel];
    self.downloadSession = nil;
    [self.downloadTasks removeAllObjects];
    [self.downloadPathsByDownloadId removeAllObjects];
    [self.downloadPathsByTask removeAllObjects];
    [self.downloadIdsByTask removeAllObjects];
    [self.downloadBytesByTask removeAllObjects];
    [self.downloadTotalsByTask removeAllObjects];
    [self.cancelledDownloads removeAllObjects];
    [self.tooLargeDownloads removeAllObjects];
    [self.finishedDownloads removeAllObjects];
    [self.webKitDownloads removeAllObjects];
    [self.webKitDownloadIds removeAllObjects];
    [self.webKitDownloadPaths removeAllObjects];
    [self.webKitDownloadBytes removeAllObjects];
    [self.webKitDownloadTotals removeAllObjects];
    if (self.messageHandler) {
        self.messageHandler.owner = nil;
        if (self.webView) {
            [self.webView.configuration.userContentController
                removeScriptMessageHandlerForName:@"naxui"];
        }
        self.messageHandler = nil;
    }
    if (self.webView) {
        self.webView.navigationDelegate = nil;
        self.webView.UIDelegate = nil;
        [self.webView stopLoading];
    }
    if (self.window) {
        self.window.delegate = nil;
        [self.window orderOut:nil];
        [self.window close];
    }
    self.window = nil;
    self.webView = nil;
    [self.schemeHandlers removeAllObjects];
    self.schemeHandlers = nil;
    [self.stoppedSchemeTasks removeAllObjects];
    self.stoppedSchemeTasks = nil;
    [self.outbound removeAllObjects];
    self.outbound = nil;
    if (self.bridge) {
        wv_bridge_free(self.bridge);
        self.bridge = NULL;
    }
}

- (void)terminateRunLoop {
    self.terminated = YES;
    self.ready = NO;
}

- (void)setTitleText:(NSString *)title {
    if (self.window) self.window.title = title ?: @"NaxUI";
}

- (void)setContentSizeWidth:(int)width height:(int)height {
    if (width < 1 || height < 1 || !self.window) return;
    self.contentWidth = width;
    self.contentHeight = height;
    [self.window setContentSize:NSMakeSize(width, height)];
}

- (void)loadHTML:(NSString *)html {
    if (!self.webView || !html) return;
    self.pageLoaded = NO;
    self.bridgeReady = NO;
    self.failed = NO;
    [self.webView loadHTMLString:html baseURL:nil];
}

- (void)navigateTo:(NSString *)url {
    if (!self.webView || !url) return;
    NSURL *parsed = [NSURL URLWithString:url];
    if (!parsed) {
        NSString *message = [NSString stringWithFormat:
            @"invalid WebView URL: %@", url];
        self.diagnosticText = message;
        wv_set_diagnostic(message);
        return;
    }
    self.pageLoaded = NO;
    self.bridgeReady = NO;
    self.failed = NO;
    fprintf(stderr, "webview: navigate %s\n", url.UTF8String);
    fflush(stderr);
    [self.webView loadRequest:[NSURLRequest requestWithURL:parsed]];
}

- (void)evaluate:(NSString *)javascript {
    if (!self.webView || !javascript) return;
    __weak NaxUIWebViewHost *weakSelf = self;
    [self.webView evaluateJavaScript:javascript
                   completionHandler:^(id result, NSError *error) {
        NaxUIWebViewHost *strongSelf = weakSelf;
        if (!strongSelf || strongSelf.destroyed) return;
        if (error) {
            strongSelf.failed = YES;
            strongSelf->_lastEval[0] = 0;
            NSString *message = [NSString stringWithFormat:
                @"WKWebView evaluateJavaScript failed: %@",
                error.localizedDescription ?: @"unknown error"];
            strongSelf.diagnosticText = message;
            wv_set_diagnostic(message);
            fprintf(stderr, "webview: %s\n", message.UTF8String);
            fflush(stderr);
            return;
        }
        NSString *json = wv_json_fragment(result);
        snprintf(strongSelf->_lastEval, sizeof(strongSelf->_lastEval), "%s",
                 json.UTF8String ?: "");
    }];
}

- (void)enqueueNativeMessage:(NSString *)message {
    if (self.destroyed || !message) return;
    [self.outbound addObject:message];
    if (self.outbound.count > WV_OUTBOUND_QUEUE) {
        [self.outbound removeObjectAtIndex:0];
        fprintf(stderr,
                "webview: native message queue exceeded %d; dropped oldest\n",
                WV_OUTBOUND_QUEUE);
        fflush(stderr);
    }
    [self flushOutbound];
}

- (void)flushOutbound {
    if (self.destroyed || !self.bridgeReady || self.flushing ||
        self.outbound.count == 0 || !self.webView) {
        return;
    }
    NSString *message = self.outbound.firstObject;
    NSString *literal = wv_json_fragment(message);
    NSString *javascript = [NSString stringWithFormat:
        @"(function(){"
        "if(!window.naxui||typeof window.naxui.receive!=='function'){"
        "throw new Error('naxui bridge is not installed');"
        "}"
        "window.naxui.receive(%@);return 1;"
        "})();", literal];
    self.flushing = YES;
    __weak NaxUIWebViewHost *weakSelf = self;
    [self.webView evaluateJavaScript:javascript
                   completionHandler:^(id result, NSError *error) {
        NaxUIWebViewHost *strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.flushing = NO;
        if (strongSelf.destroyed) return;
        if (error) {
            NSString *detail = error.localizedDescription ?: @"unknown error";
            NSString *diagnostic = [NSString stringWithFormat:
                @"WKWebView native->page delivery failed; message retained: %@",
                detail];
            strongSelf.diagnosticText = diagnostic;
            wv_set_diagnostic(diagnostic);
            fprintf(stderr, "webview: %s\n", diagnostic.UTF8String);
            fflush(stderr);
            return;
        }
        if (strongSelf.outbound.count > 0 &&
            [strongSelf.outbound.firstObject isEqualToString:message]) {
            [strongSelf.outbound removeObjectAtIndex:0];
        }
        [strongSelf flushOutbound];
    }];
}

- (void)pushPageMessage:(NSString *)message {
    if (self.destroyed || !message) return;
    int next = _messageTail;
    snprintf(_messages[next], sizeof(_messages[next]), "%s",
             message.UTF8String ?: "");
    _messageTail = (next + 1) % WV_MSG_QUEUE;
    if (_messageTail == _messageHead) {
        _messageHead = (_messageHead + 1) % WV_MSG_QUEUE;
    }
}

- (const char *)pollPageMessage {
    if (_messageHead == _messageTail) return NULL;
    const char *out = _messages[_messageHead];
    _messageHead = (_messageHead + 1) % WV_MSG_QUEUE;
    return out;
}

- (const char *)lastEval {
    return _lastEval;
}

- (BOOL)windowShouldClose:(NSWindow *)sender {
    (void) sender;
    [self terminateRunLoop];
    return YES;
}

- (void)windowWillClose:(NSNotification *)notification {
    (void) notification;
    [self terminateRunLoop];
}

- (void)webView:(WKWebView *)webView
    didStartProvisionalNavigation:(WKNavigation *)navigation {
    (void) webView;
    (void) navigation;
    self.pageLoaded = NO;
    self.bridgeReady = NO;
    self.failed = NO;
}

- (void)webView:(WKWebView *)webView
    didFinishNavigation:(WKNavigation *)navigation {
    (void) webView;
    (void) navigation;
    self.pageLoaded = YES;
    self.bridgeReady = YES;
    self.failed = NO;
    [self processNativeRequests];
    [self flushOutbound];
    [self flushTypedOutbound];
}

- (void)webView:(WKWebView *)webView
    didFailNavigation:(WKNavigation *)navigation
             withError:(NSError *)error {
    (void) webView;
    (void) navigation;
    self.failed = YES;
    self.bridgeReady = NO;
    NSString *message = [NSString stringWithFormat:
        @"WKWebView navigation failed: %@",
        error.localizedDescription ?: @"unknown error"];
    self.diagnosticText = message;
    wv_set_diagnostic(message);
    fprintf(stderr, "webview: %s\n", message.UTF8String);
    fflush(stderr);
}

- (void)webView:(WKWebView *)webView
    didFailProvisionalNavigation:(WKNavigation *)navigation
                       withError:(NSError *)error {
    [self webView:webView didFailNavigation:navigation withError:error];
}

- (void)webViewWebContentProcessDidTerminate:(WKWebView *)webView {
    (void) webView;
    self.ready = NO;
    self.failed = YES;
    self.bridgeReady = NO;
    NSString *message =
        @"WKWebView web content process terminated; recreate the view.";
    self.diagnosticText = message;
    wv_set_diagnostic(message);
    fprintf(stderr, "webview: %s\n", message.UTF8String);
    fflush(stderr);
}

static NSValue *wv_download_key(WKDownload *download) {
    return [NSValue valueWithPointer:(__bridge const void *) download];
}

static NSDictionary *wv_payload_dictionary(NSString *text) {
    if (!text.length) return @{};
    NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
    if (!data) return @{};
    id value = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    return [value isKindOfClass:[NSDictionary class]] ? value : @{};
}

static NSString *wv_mime_type_for_path(NSString *path) {
    NSString *extension = path.pathExtension.lowercaseString;
    if ([extension isEqualToString:@"html"] || [extension isEqualToString:@"htm"]) {
        return @"text/html; charset=utf-8";
    }
    if ([extension isEqualToString:@"css"]) return @"text/css; charset=utf-8";
    if ([extension isEqualToString:@"js"] || [extension isEqualToString:@"mjs"]) {
        return @"text/javascript; charset=utf-8";
    }
    if ([extension isEqualToString:@"json"]) return @"application/json";
    if ([extension isEqualToString:@"svg"]) return @"image/svg+xml";
    if ([extension isEqualToString:@"png"]) return @"image/png";
    if ([extension isEqualToString:@"jpg"] || [extension isEqualToString:@"jpeg"]) {
        return @"image/jpeg";
    }
    if ([extension isEqualToString:@"gif"]) return @"image/gif";
    if ([extension isEqualToString:@"pdf"]) return @"application/pdf";
    if ([extension isEqualToString:@"txt"] || [extension isEqualToString:@"md"]) {
        return @"text/plain; charset=utf-8";
    }
    return @"application/octet-stream";
}

- (NSString *)bridgeError {
    if (!self.bridge) return @"WebView bridge is not initialized";
    const char *text = wv_bridge_last_error(self.bridge);
    if (text && *text) return wv_string(text);
    const char *config = wv_bridge_config_error(self.bridge);
    return config && *config ? wv_string(config) : @"no bridge error";
}

- (void)emitEvent:(NSString *)event payload:(NSDictionary *)payload {
    if (!self.bridge || self.destroyed) return;
    NSString *json = wv_json_object(payload ?: @{});
    if (!json) {
        json = @"{}";
    }
    wv_bridge_emit(self.bridge, event.UTF8String, json.UTF8String);
    wv_bridge_emit_native_event(self.bridge, event.UTF8String, json.UTF8String);
    [self flushTypedOutbound];
}

- (void)respondRequest:(NSString *)requestId
                result:(NSDictionary *)result {
    if (!self.bridge || !requestId) return;
    NSString *json = wv_json_object(result ?: @{});
    if (!json) json = @"{}";
    char error[WV_BRIDGE_MAX_REASON] = "";
    int rc = wv_bridge_respond_ok(self.bridge, requestId.UTF8String,
                                   json.UTF8String, error, sizeof(error));
    if (rc != 0) {
        self.diagnosticText = [NSString stringWithFormat:
            @"typed response rejected: %s", error[0] ? error : "unknown error"];
        wv_set_diagnostic(self.diagnosticText);
    }
    [self flushTypedOutbound];
}

- (void)respondError:(NSString *)requestId
                 code:(NSString *)code
              message:(NSString *)message {
    if (!self.bridge || !requestId) return;
    int rc = wv_bridge_respond_error(self.bridge, requestId.UTF8String,
                                      code.UTF8String, message.UTF8String);
    if (rc != 0) {
        self.diagnosticText = @"typed error response was rejected";
        wv_set_diagnostic(self.diagnosticText);
    }
    [self flushTypedOutbound];
}

- (void)openExternalURL:(NSURL *)url {
    if (!url || !self.bridge) return;
    char reason[WV_BRIDGE_MAX_REASON] = "";
    if (!wv_bridge_check_url(self.bridge, url.absoluteString.UTF8String,
                             WV_URL_EXTERNAL, reason, sizeof(reason))) {
        [self emitEvent:@"navigation.denied"
               payload:@{@"url": url.absoluteString ?: @"",
                         @"reason": wv_string(reason)}];
        return;
    }
    BOOL opened = [[NSWorkspace sharedWorkspace] openURL:url];
    [self emitEvent:@"navigation.external"
            payload:@{@"url": url.absoluteString ?: @"",
                      @"opened": @(opened)}];
}

- (NSString *)downloadIdForTask:(NSURLSessionDownloadTask *)task {
    if (!task) return @"";
    return self.downloadIdsByTask[[@(task.taskIdentifier) stringValue]] ?: @"";
}

- (void)finishNativeDownloadTask:(NSURLSessionDownloadTask *)task
                           error:(NSError *)error
                          source:(NSURL *)source {
    NSString *taskKey = [@(task.taskIdentifier) stringValue];
    NSString *downloadId = self.downloadIdsByTask[taskKey];
    NSString *path = self.downloadPathsByTask[taskKey];
    if (!downloadId || !path) return;
    if ([self.finishedDownloads containsObject:downloadId]) {
        [self.downloadTasks removeObjectForKey:downloadId];
        return;
    }
    [self.finishedDownloads addObject:downloadId];
    if (error) {
        if ([self.tooLargeDownloads containsObject:downloadId]) {
            [self emitEvent:@"download.error"
                   payload:@{@"downloadId": downloadId,
                             @"code": @"DOWNLOAD_TOO_LARGE",
                             @"message": @"downloaded file exceeds maxBytes"}];
        } else if ([self.cancelledDownloads containsObject:downloadId]) {
            [self emitEvent:@"download.cancelled" payload:@{@"downloadId": downloadId}];
        } else {
            [self emitEvent:@"download.error"
                   payload:@{@"downloadId": downloadId,
                             @"code": @"DOWNLOAD_FAILED",
                             @"message": error.localizedDescription ?: @"download failed"}];
        }
        [self.downloadTasks removeObjectForKey:downloadId];
        [self.downloadPathsByDownloadId removeObjectForKey:downloadId];
        [self.downloadIdsByTask removeObjectForKey:taskKey];
        [self.downloadPathsByTask removeObjectForKey:taskKey];
        [self.downloadBytesByTask removeObjectForKey:taskKey];
        [self.downloadTotalsByTask removeObjectForKey:taskKey];
        [self.tooLargeDownloads removeObject:downloadId];
        [self.cancelledDownloads removeObject:downloadId];
        return;
    }

    NSNumber *bytes = @(0);
    if (source) {
        NSDictionary *attributes =
            [[NSFileManager defaultManager] attributesOfItemAtPath:source.path
                                                            error:nil];
        bytes = attributes[NSFileSize] ?: @(0);
    }
    long long maxBytes = wv_bridge_max_download_bytes(self.bridge);
    if (maxBytes > 0 && bytes.longLongValue > maxBytes) {
        [self emitEvent:@"download.error"
               payload:@{@"downloadId": downloadId,
                         @"code": @"DOWNLOAD_TOO_LARGE",
                         @"message": @"downloaded file exceeds maxBytes"}];
        [self.downloadTasks removeObjectForKey:downloadId];
        [self.downloadPathsByDownloadId removeObjectForKey:downloadId];
        [self.downloadIdsByTask removeObjectForKey:taskKey];
        [self.downloadPathsByTask removeObjectForKey:taskKey];
        [self.downloadBytesByTask removeObjectForKey:taskKey];
        [self.downloadTotalsByTask removeObjectForKey:taskKey];
        return;
    }

    NSURL *destination = [NSURL fileURLWithPath:path];
    NSFileManager *manager = [NSFileManager defaultManager];
    if ([[NSFileManager defaultManager] fileExistsAtPath:path]) {
        [self emitEvent:@"download.error"
               payload:@{@"downloadId": downloadId,
                         @"code": @"DESTINATION_EXISTS",
                         @"message": @"destination already exists"}];
        [self.downloadTasks removeObjectForKey:downloadId];
        [self.downloadPathsByDownloadId removeObjectForKey:downloadId];
        [self.downloadIdsByTask removeObjectForKey:taskKey];
        [self.downloadPathsByTask removeObjectForKey:taskKey];
        [self.downloadBytesByTask removeObjectForKey:taskKey];
        [self.downloadTotalsByTask removeObjectForKey:taskKey];
        return;
    }
    NSError *moveError = nil;
    if (![manager moveItemAtURL:source toURL:destination error:&moveError]) {
        [self emitEvent:@"download.error"
               payload:@{@"downloadId": downloadId,
                         @"code": @"WRITE_FAILED",
                         @"message": moveError.localizedDescription ?: @"could not write download"}];
    } else {
        [self emitEvent:@"download.completed"
               payload:@{@"downloadId": downloadId,
                         @"path": path,
                         @"bytes": bytes}];
    }
    [self.downloadTasks removeObjectForKey:downloadId];
    [self.downloadPathsByDownloadId removeObjectForKey:downloadId];
    [self.downloadIdsByTask removeObjectForKey:taskKey];
    [self.downloadPathsByTask removeObjectForKey:taskKey];
    [self.downloadBytesByTask removeObjectForKey:taskKey];
    [self.downloadTotalsByTask removeObjectForKey:taskKey];
}

- (void)URLSession:(NSURLSession *)session
              downloadTask:(NSURLSessionDownloadTask *)downloadTask
             didWriteData:(int64_t)bytesWritten
        totalBytesWritten:(int64_t)totalBytesWritten
totalBytesExpectedToWrite:(int64_t)totalBytesExpectedToWrite {
    (void) session;
    NSString *taskKey = [@(downloadTask.taskIdentifier) stringValue];
    NSString *downloadId = self.downloadIdsByTask[taskKey];
    if (!downloadId) return;
    [self.downloadBytesByTask setObject:@(totalBytesWritten) forKey:taskKey];
    [self.downloadTotalsByTask setObject:@(totalBytesExpectedToWrite)
                                  forKey:taskKey];
    [self emitEvent:@"download.progress"
           payload:@{@"downloadId": downloadId,
                     @"receivedBytes": @(totalBytesWritten),
                     @"totalBytes": @(totalBytesExpectedToWrite)}];
    long long maxBytes = wv_bridge_max_download_bytes(self.bridge);
    if (maxBytes > 0 && totalBytesWritten > maxBytes) {
        [self.tooLargeDownloads addObject:downloadId];
        [self.cancelledDownloads addObject:downloadId];
        [downloadTask cancel];
    }
}

- (void)URLSession:(NSURLSession *)session
              downloadTask:(NSURLSessionDownloadTask *)downloadTask
             didReceiveResponse:(NSURLResponse *)response
    completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler {
    (void) session;
    NSString *taskKey = [@(downloadTask.taskIdentifier) stringValue];
    NSString *downloadId = self.downloadIdsByTask[taskKey];
    long long expected = response.expectedContentLength;
    if (downloadId && expected > 0) {
        [self.downloadTotalsByTask setObject:@(expected) forKey:taskKey];
    }
    long long maxBytes = wv_bridge_max_download_bytes(self.bridge);
    if (downloadId && maxBytes > 0 && expected > maxBytes) {
        [self.tooLargeDownloads addObject:downloadId];
        [self.cancelledDownloads addObject:downloadId];
        completionHandler(NSURLSessionResponseCancel);
        return;
    }
    completionHandler(NSURLSessionResponseAllow);
}

- (void)URLSession:(NSURLSession *)session
              downloadTask:(NSURLSessionDownloadTask *)downloadTask
             didFinishDownloadingToURL:(NSURL *)location {
    (void) session;
    [self finishNativeDownloadTask:downloadTask error:nil source:location];
}

- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
    didCompleteWithError:(NSError *)error {
    (void) session;
    if ([task isKindOfClass:[NSURLSessionDownloadTask class]]) {
        [self finishNativeDownloadTask:(NSURLSessionDownloadTask *) task
                                  error:error
                                 source:nil];
    }
}

- (void)startDownloadAt:(NSString *)url
               filename:(NSString *)filename
              requestId:(NSString *)requestId {
    if (!self.bridge || !wv_bridge_configured(self.bridge)) {
        [self respondError:requestId code:@"POLICY_REQUIRED"
                    message:@"download policy is not configured"];
        return;
    }
    NSURL *parsed = [NSURL URLWithString:url ?: @""];
    NSString *scheme = parsed.scheme.lowercaseString;
    if (!parsed || !parsed.host ||
        !([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"])) {
        [self respondError:requestId code:@"INVALID_DOWNLOAD_URL"
                    message:@"download URL must be an absolute http(s) URL"];
        return;
    }
    char downloadReason[WV_BRIDGE_MAX_REASON] = "";
    if (!wv_bridge_check_download_url(self.bridge, parsed.absoluteString.UTF8String,
                                      downloadReason, sizeof(downloadReason))) {
        [self respondError:requestId code:@"DOWNLOAD_ORIGIN_DENIED"
                    message:wv_string(downloadReason)];
        return;
    }
    char path[WV_BRIDGE_MAX_PATH] = "";
    char reason[WV_BRIDGE_MAX_REASON] = "";
    if (!wv_bridge_resolve_file(self.bridge, WV_RESOLVE_DOWNLOAD,
                                filename.UTF8String, path, sizeof(path),
                                reason, sizeof(reason))) {
        [self respondError:requestId code:@"DOWNLOAD_REJECTED"
                    message:wv_string(reason)];
        return;
    }
    if (!self.downloadSession) {
        NSURLSessionConfiguration *configuration =
            [NSURLSessionConfiguration defaultSessionConfiguration];
        self.downloadSession =
            [NSURLSession sessionWithConfiguration:configuration
                                          delegate:self
                                     delegateQueue:NSOperationQueue.mainQueue];
    }
    NSURLSessionDownloadTask *task = [self.downloadSession downloadTaskWithURL:parsed];
    if (!task) {
        [self respondError:requestId code:@"DOWNLOAD_FAILED"
                    message:@"could not create download task"];
        return;
    }
    NSUInteger sequence = (NSUInteger) ++self.nextDownloadSeq;
    NSString *downloadId = [NSString stringWithFormat:@"d-%lu-%lld",
                            (unsigned long) sequence,
                            (long long) (NSDate.date.timeIntervalSince1970 * 1000)];
    NSString *taskKey = [@(task.taskIdentifier) stringValue];
    task.taskDescription = downloadId;
    [self.downloadTasks setObject:task forKey:downloadId];
    [self.downloadIdsByTask setObject:downloadId forKey:taskKey];
    [self.downloadPathsByTask setObject:wv_string(path) forKey:taskKey];
    [self.downloadPathsByDownloadId setObject:wv_string(path) forKey:downloadId];
    [self emitEvent:@"download.started"
           payload:@{@"downloadId": downloadId,
                     @"url": parsed.absoluteString,
                     @"path": wv_string(path),
                     @"totalBytes": @(0)}];
    [task resume];
    [self respondRequest:requestId
                  result:@{@"downloadId": downloadId, @"path": wv_string(path)}];
}

- (void)cancelDownloadById:(NSString *)downloadId requestId:(NSString *)requestId {
    if (!self.bridge || !downloadId.length) {
        [self respondError:requestId code:@"INVALID_DOWNLOAD_ID"
                    message:@"download id is missing"];
        return;
    }
    NSURLSessionDownloadTask *task = self.downloadTasks[downloadId];
    if (task) {
        [self.cancelledDownloads addObject:downloadId];
        [self.finishedDownloads addObject:downloadId];
        [task cancel];
        [self emitEvent:@"download.cancelled" payload:@{@"downloadId": downloadId}];
        [self respondRequest:requestId result:@{@"cancelled": @YES}];
        return;
    }
    WKDownload *webKitDownload = self.webKitDownloads[downloadId];
    if (webKitDownload) {
        [self.cancelledDownloads addObject:downloadId];
        [self.finishedDownloads addObject:downloadId];
        [webKitDownload cancel:nil];
        [self emitEvent:@"download.cancelled" payload:@{@"downloadId": downloadId}];
        [self respondRequest:requestId result:@{@"cancelled": @YES}];
        return;
    }
    [self respondError:requestId code:@"UNKNOWN_DOWNLOAD"
                message:@"download id is not active"];
}

- (void)startPrintPDF:(NSString *)filename requestId:(NSString *)requestId {
    if (!self.bridge || !wv_bridge_configured(self.bridge)) {
        [self respondError:requestId code:@"POLICY_REQUIRED"
                    message:@"print policy is not configured"];
        return;
    }
    char path[WV_BRIDGE_MAX_PATH] = "";
    char reason[WV_BRIDGE_MAX_REASON] = "";
    if (!wv_bridge_resolve_file(self.bridge, WV_RESOLVE_PRINT,
                                filename.UTF8String, path, sizeof(path),
                                reason, sizeof(reason))) {
        [self respondError:requestId code:@"PRINT_REJECTED"
                    message:wv_string(reason)];
        return;
    }
    NSString *pathString = wv_string(path);
    NSURL *destination = [NSURL fileURLWithPath:pathString];
    void (^finish)(NSData *) = ^(NSData *pdf) {
        if (!pdf.length) {
            [self respondError:requestId code:@"PRINT_FAILED"
                        message:@"WebView PDF rendering returned no data"];
            return;
        }
        NSError *writeError = nil;
        if (![pdf writeToURL:destination options:NSDataWritingAtomic error:&writeError]) {
            [self respondError:requestId code:@"PRINT_WRITE_FAILED"
                        message:writeError.localizedDescription ?: @"could not write PDF"];
            return;
        }
        [self emitEvent:@"print.completed"
               payload:@{@"path": pathString, @"bytes": @(pdf.length)}];
        [self respondRequest:requestId
                      result:@{@"path": pathString, @"bytes": @(pdf.length)}];
    };
    if (@available(macOS 11.0, *)) {
        WKPDFConfiguration *configuration = [[WKPDFConfiguration alloc] init];
        [self.webView createPDFWithConfiguration:configuration
                               completionHandler:^(NSData *pdf, NSError *error) {
            if (error) {
                [self respondError:requestId code:@"PRINT_FAILED"
                            message:error.localizedDescription ?: @"WebView PDF rendering failed"];
                return;
            }
            finish(pdf);
        }];
        return;
    }
    NSMutableData *pdf = [NSMutableData data];
    NSPrintInfo *info = [[NSPrintInfo alloc] init];
    info.jobDisposition = NSPrintSaveJob;
    NSPrintOperation *operation =
        [NSPrintOperation PDFOperationWithView:self.webView
                                    insideRect:self.webView.bounds
                                       toData:pdf
                                    printInfo:info];
    operation.showsPrintPanel = NO;
    operation.showsProgressPanel = NO;
    if (!operation || ![operation runOperation]) {
        [self respondError:requestId code:@"PRINT_FAILED"
                    message:@"WebView PDF rendering failed"];
        return;
    }
    finish(pdf);
}

- (void)startPrintDialogWithRequestId:(NSString *)requestId {
    if (!self.bridge || !wv_bridge_configured(self.bridge)) {
        [self respondError:requestId code:@"POLICY_REQUIRED"
                    message:@"print policy is not configured"];
        return;
    }
    NSPrintOperation *operation =
        [self.webView printOperationWithPrintInfo:NSPrintInfo.sharedPrintInfo];
    if (!operation) {
        [self respondError:requestId code:@"PRINT_FAILED"
                    message:@"WKWebView did not provide a print operation"];
        return;
    }
    operation.showsPrintPanel = YES;
    operation.showsProgressPanel = YES;
    BOOL started = [operation runOperation];
    [self respondRequest:requestId result:@{@"started": @(started)}];
}

- (NSString *)_typedPayloadForRequest:(NSString *)payload {
    return payload.length ? payload : @"{}";
}

- (void)processNativeRequests {
    if (!self.bridge || self.destroyed) return;
    while (true) {
        const char *raw = wv_bridge_take_native_request(self.bridge);
        if (!raw) break;
        char copy[NAXUI_SCHEMA_MAX_MESSAGE_BYTES];
        snprintf(copy, sizeof(copy), "%s", raw);
        wv_bridge_pop_native_request(self.bridge);

        char requestId[WV_BRIDGE_MAX_ID + 1] = "";
        char method[WV_BRIDGE_MAX_NAME + 1] = "";
        char payload[NAXUI_SCHEMA_MAX_MESSAGE_BYTES] = "{}";
        char reason[WV_BRIDGE_MAX_REASON] = "";
        NSString *requestIdString = @"";
        if (!wv_bridge_parse_request(copy, requestId, sizeof(requestId),
                                     method, sizeof(method), payload,
                                     sizeof(payload), reason, sizeof(reason))) {
            self.diagnosticText = [NSString stringWithFormat:
                @"native typed request rejected: %s", reason];
            wv_set_diagnostic(self.diagnosticText);
            [self emitEvent:@"bridge.error"
                   payload:@{@"code": @"INVALID_REQUEST",
                             @"message": wv_string(reason)}];
            continue;
        }
        requestIdString = wv_string(requestId);
        NSString *methodString = wv_string(method);
        NSDictionary *params = wv_payload_dictionary(wv_string(payload));

        if ([methodString isEqualToString:@"navigation.navigate"]) {
            NSString *url = [params[@"url"] isKindOfClass:[NSString class]]
                ? params[@"url"] : nil;
            char reason[WV_BRIDGE_MAX_REASON] = "";
            if (!url || !wv_bridge_check_url(self.bridge, url.UTF8String,
                                             WV_URL_NAVIGATION, reason,
                                             sizeof(reason))) {
                NSString *message = wv_string(reason);
                [self emitEvent:@"navigation.denied"
                       payload:@{@"url": url ?: @"", @"reason": message}];
                [self respondError:requestIdString code:@"NAVIGATION_DENIED"
                            message:message];
                continue;
            }
            [self navigateTo:url];
            [self respondRequest:requestIdString result:@{@"url": url}];
            continue;
        }
        if ([methodString isEqualToString:@"download.start"]) {
            NSString *url = [params[@"url"] isKindOfClass:[NSString class]]
                ? params[@"url"] : nil;
            NSString *filename = [params[@"filename"] isKindOfClass:[NSString class]]
                ? params[@"filename"] : nil;
            if (!url || !filename) {
                [self respondError:requestIdString code:@"INVALID_PARAMS"
                            message:@"download.start requires url and filename"];
            } else {
                [self startDownloadAt:url filename:filename
                             requestId:requestIdString];
            }
            continue;
        }
        if ([methodString isEqualToString:@"download.cancel"]) {
            NSString *downloadId = [params[@"downloadId"] isKindOfClass:[NSString class]]
                ? params[@"downloadId"] : nil;
            [self cancelDownloadById:downloadId requestId:requestIdString];
            continue;
        }
        if ([methodString isEqualToString:@"print.pdf"]) {
            NSString *filename = [params[@"filename"] isKindOfClass:[NSString class]]
                ? params[@"filename"] : nil;
            if (!filename) {
                [self respondError:requestIdString code:@"INVALID_PARAMS"
                            message:@"print.pdf requires filename"];
            } else {
                [self startPrintPDF:filename requestId:requestIdString];
            }
            continue;
        }
        if ([methodString isEqualToString:@"print.dialog"]) {
            [self startPrintDialogWithRequestId:requestIdString];
            continue;
        }
        if ([methodString isEqualToString:@"protocol.register"]) {
            NSString *scheme = [params[@"scheme"] isKindOfClass:[NSString class]]
                ? params[@"scheme"] : nil;
            NSString *root = [params[@"root"] isKindOfClass:[NSString class]]
                ? params[@"root"] : nil;
            char configuredRoot[WV_BRIDGE_MAX_PATH] = "";
            if (!scheme || !root ||
                !wv_bridge_protocol_root(self.bridge, scheme.UTF8String,
                                         configuredRoot, sizeof(configuredRoot)) ||
                strcmp(configuredRoot, root.UTF8String) != 0) {
                [self respondError:requestIdString code:@"POLICY_REJECTED"
                            message:@"protocol scheme/root is not in the construction policy"];
            } else {
                BOOL registered = NO;
                for (NaxUIURLSchemeHandler *handler in self.schemeHandlers) {
                    if ([handler.scheme caseInsensitiveCompare:scheme] == NSOrderedSame) {
                        registered = YES;
                        break;
                    }
                }
                if (!registered) {
                    [self respondError:requestIdString
                                  code:@"UNSUPPORTED_AFTER_CONSTRUCTION"
                               message:@"custom schemes must be registered via create_with_policy"];
                } else {
                    [self respondRequest:requestIdString
                                  result:@{@"scheme": scheme, @"root": root}];
                }
            }
            continue;
        }
        [self respondError:requestIdString code:@"UNSUPPORTED_METHOD"
                    message:@"native method is not implemented by macOS"];
    }
}

- (void)flushTypedOutbound {
    if (self.destroyed || !self.bridgeReady || self.typedFlushing || !self.webView) {
        return;
    }
    const char *message = wv_bridge_peek_outbound(self.bridge);
    if (!message) return;
    NSString *text = wv_string(message);
    NSString *literal = wv_json_fragment(text);
    NSString *javascript = [NSString stringWithFormat:
        @"(function(){"
         "var raw=%@;"
         "if(window.naxui&&window.naxui._typed&&"
         "typeof window.naxui._typed.receive==='function'){"
         "return window.naxui._typed.receive(raw);"
         "}"
         "if(window.naxui&&typeof window.naxui.receive==='function'){"
         "window.naxui.receive(raw);return true;"
         "}"
         "throw new Error('naxui typed receive is not installed');"
        "})();", literal];
    self.typedFlushing = YES;
    __weak NaxUIWebViewHost *weakSelf = self;
    [self.webView evaluateJavaScript:javascript
                   completionHandler:^(id result, NSError *error) {
        NaxUIWebViewHost *strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.typedFlushing = NO;
        if (strongSelf.destroyed) return;
        if (error) {
            strongSelf.diagnosticText = [NSString stringWithFormat:
                @"WKWebView typed delivery failed; payload retained: %@",
                error.localizedDescription ?: @"unknown error"];
            wv_set_diagnostic(strongSelf.diagnosticText);
            return;
        }
        wv_bridge_pop_outbound(strongSelf.bridge);
        [strongSelf flushTypedOutbound];
    }];
}

- (const char *)pollHostRequest {
    _pollScratch[0] = 0;
    if (!self.bridge || self.destroyed) return _pollScratch;
    const char *request = wv_bridge_take_host_request(self.bridge);
    if (request) {
        snprintf(_pollScratch, sizeof(_pollScratch), "%s", request);
        wv_bridge_pop_host_request(self.bridge);
    }
    return _pollScratch;
}

- (const char *)pollNativeEvent {
    _pollScratch[0] = 0;
    if (!self.bridge || self.destroyed) return _pollScratch;
    const char *event = wv_bridge_take_native_event(self.bridge);
    if (event) {
        snprintf(_pollScratch, sizeof(_pollScratch), "%s", event);
        wv_bridge_pop_native_event(self.bridge);
    }
    return _pollScratch;
}

- (void)deliverDropPaths:(NSArray<NSString *> *)paths {
    if (!self.bridge || !paths) return;
    NSString *json = wv_json_object(@{@"paths": paths});
    if (!json) {
        [self emitEvent:@"bridge.error"
               payload:@{@"code": @"DROP_REJECTED",
                         @"message": @"dropped paths could not be serialized"}];
        return;
    }
    if (!wv_bridge_deliver_drop_paths(self.bridge, json.UTF8String)) {
        NSString *message = [self bridgeError];
        [self emitEvent:@"bridge.error"
               payload:@{@"code": @"DROP_REJECTED", @"message": message}];
        return;
    }
    [self flushTypedOutbound];
}

- (void)markSchemeTaskStopped:(id<WKURLSchemeTask>)task {
    if (!task) return;
    NSValue *key = [NSValue valueWithPointer:(__bridge const void *) task];
    [self.stoppedSchemeTasks addObject:key];
}

- (BOOL)schemeTaskIsStopped:(id<WKURLSchemeTask>)task {
    if (!task) return YES;
    NSValue *key = [NSValue valueWithPointer:(__bridge const void *) task];
    return [self.stoppedSchemeTasks containsObject:key];
}

- (void)handleSchemeTask:(id<WKURLSchemeTask>)task scheme:(NSString *)scheme {
    if (!task || !scheme || [self schemeTaskIsStopped:task]) return;
    NSURL *url = task.request.URL;
    if (!url) return;
    fprintf(stderr, "webview: protocol request %s\n",
            url.absoluteString.UTF8String ?: "");
    fflush(stderr);
    char path[WV_BRIDGE_MAX_PATH] = "";
    char reason[WV_BRIDGE_MAX_REASON] = "";
    if (!wv_bridge_resolve_protocol_path(self.bridge, scheme.UTF8String,
                                         url.path.UTF8String, path,
                                         sizeof(path), reason,
                                         sizeof(reason))) {
        fprintf(stderr, "webview: protocol denied %s: %s\n",
                url.absoluteString.UTF8String ?: "",
                reason[0] ? reason : "unknown");
        fflush(stderr);
        [self emitEvent:@"protocol.request"
               payload:@{@"scheme": scheme,
                         @"path": url.path ?: @"",
                         @"status": @"denied"}];
        NSError *error = [NSError errorWithDomain:@"NaxUIWebView"
                                             code:1
                                         userInfo:@{NSLocalizedDescriptionKey:
                                                        wv_string(reason)}];
        [task didFailWithError:error];
        return;
    }
    NSString *resolved = wv_string(path);
    NSData *data = [NSData dataWithContentsOfFile:resolved];
    if (!data) {
        fprintf(stderr, "webview: protocol missing %s\n",
                resolved.UTF8String ?: "");
        fflush(stderr);
        [self emitEvent:@"protocol.request"
               payload:@{@"scheme": scheme,
                         @"path": url.path ?: @"",
                         @"status": @"not-found"}];
        NSError *error = [NSError errorWithDomain:@"NaxUIWebView"
                                             code:2
                                         userInfo:@{NSLocalizedDescriptionKey:
                                                        @"protocol file could not be read"}];
        [task didFailWithError:error];
        return;
    }
    NSString *mimeType = wv_mime_type_for_path(resolved);
    NSHTTPURLResponse *response =
        [[NSHTTPURLResponse alloc] initWithURL:url
                                    statusCode:200
                                   HTTPVersion:@"HTTP/1.1"
                                 headerFields:@{
        @"Content-Type": mimeType ?: @"application/octet-stream",
        @"Content-Length": [NSString stringWithFormat:@"%lu",
                            (unsigned long) data.length],
        @"Cache-Control": @"no-store"
    }];
    [task didReceiveResponse:response];
    [task didReceiveData:data];
    [task didFinish];
    [self emitEvent:@"protocol.request"
           payload:@{@"scheme": scheme,
                     @"path": url.path ?: @"",
                     @"status": @"served"}];
}

- (void)download:(WKDownload *)download
    decideDestinationUsingResponse:(NSURLResponse *)response
                 suggestedFilename:(NSString *)suggestedFilename
                 completionHandler:(void (^)(NSURL * _Nullable))completionHandler {
    NSValue *key = wv_download_key(download);
    NSString *downloadId = self.webKitDownloadIds[key];
    if (!downloadId) {
        downloadId = [NSString stringWithFormat:@"wk-%lld",
                      (long long) (NSDate.date.timeIntervalSince1970 * 1000)];
        self.webKitDownloadIds[key] = downloadId;
        self.webKitDownloads[downloadId] = download;
    }
    if (!self.bridge || !wv_bridge_configured(self.bridge)) {
        [self emitEvent:@"download.error"
               payload:@{@"downloadId": downloadId,
                         @"code": @"POLICY_REQUIRED",
                         @"message": @"download policy is not configured"}];
        completionHandler(nil);
        return;
    }
    char downloadReason[WV_BRIDGE_MAX_REASON] = "";
    NSURL *requestURL = download.originalRequest.URL;
    if (!requestURL ||
        !wv_bridge_check_download_url(self.bridge,
                                      requestURL.absoluteString.UTF8String,
                                      downloadReason,
                                      sizeof(downloadReason))) {
        [self emitEvent:@"download.error"
               payload:@{@"downloadId": downloadId,
                         @"code": @"DOWNLOAD_ORIGIN_DENIED",
                         @"message": wv_string(downloadReason)}];
        completionHandler(nil);
        return;
    }
    NSString *filename = suggestedFilename.length ? suggestedFilename : @"download.bin";
    char path[WV_BRIDGE_MAX_PATH] = "";
    char reason[WV_BRIDGE_MAX_REASON] = "";
    if (!wv_bridge_resolve_file(self.bridge, WV_RESOLVE_DOWNLOAD,
                                filename.UTF8String, path, sizeof(path),
                                reason, sizeof(reason))) {
        [self emitEvent:@"download.error"
               payload:@{@"downloadId": downloadId,
                         @"code": @"DOWNLOAD_REJECTED",
                         @"message": wv_string(reason)}];
        completionHandler(nil);
        return;
    }
    NSString *destination = wv_string(path);
    self.webKitDownloadPaths[key] = destination;
    self.webKitDownloadTotals[key] = @(MAX(0, response.expectedContentLength));
    [self emitEvent:@"download.started"
           payload:@{@"downloadId": downloadId,
                     @"url": download.originalRequest.URL.absoluteString ?: @"",
                     @"path": destination,
                     @"totalBytes": @(MAX(0, response.expectedContentLength))}];
    completionHandler([NSURL fileURLWithPath:destination]);
}

- (void)webView:(WKWebView *)webView
    decidePolicyForNavigationAction:(WKNavigationAction *)navigationAction
                     decisionHandler:(void (^)(WKNavigationActionPolicy))decisionHandler {
    (void) webView;
    NSURL *url = navigationAction.request.URL;
    NSString *urlString = url.absoluteString ?: @"";
    if (navigationAction.targetFrame == nil) {
        [self openExternalURL:url];
        decisionHandler(WKNavigationActionPolicyCancel);
        return;
    }
    if ([urlString isEqualToString:@"about:blank"]) {
        [self emitEvent:@"navigation.allowed" payload:@{@"url": urlString}];
        decisionHandler(WKNavigationActionPolicyAllow);
        return;
    }
    if (!self.bridge || !wv_bridge_configured(self.bridge)) {
        [self emitEvent:@"navigation.denied"
               payload:@{@"url": urlString,
                         @"reason": @"navigation policy is not configured"}];
        decisionHandler(WKNavigationActionPolicyCancel);
        return;
    }

    char navigationReason[WV_BRIDGE_MAX_REASON] = "";
    BOOL navigationAllowed =
        wv_bridge_check_url(self.bridge, urlString.UTF8String,
                            WV_URL_NAVIGATION, navigationReason,
                            sizeof(navigationReason));
    if (!navigationAllowed) {
        [self emitEvent:@"navigation.denied"
               payload:@{@"url": urlString,
                         @"reason": wv_string(navigationReason)}];
        decisionHandler(WKNavigationActionPolicyCancel);
        return;
    }

    if (navigationAction.shouldPerformDownload) {
        char downloadReason[WV_BRIDGE_MAX_REASON] = "";
        if (!wv_bridge_check_download_url(self.bridge, urlString.UTF8String,
                                          downloadReason,
                                          sizeof(downloadReason))) {
            [self emitEvent:@"navigation.denied"
                   payload:@{@"url": urlString,
                             @"reason": wv_string(downloadReason)}];
            decisionHandler(WKNavigationActionPolicyCancel);
            return;
        }
        NSString *filename = url.lastPathComponent;
        if (!filename.length) filename = @"download.bin";
        char path[WV_BRIDGE_MAX_PATH] = "";
        char reason[WV_BRIDGE_MAX_REASON] = "";
        if (!wv_bridge_resolve_file(self.bridge, WV_RESOLVE_DOWNLOAD,
                                    filename.UTF8String, path, sizeof(path),
                                    reason, sizeof(reason))) {
            [self emitEvent:@"navigation.denied"
                   payload:@{@"url": urlString, @"reason": wv_string(reason)}];
            decisionHandler(WKNavigationActionPolicyCancel);
            return;
        }
        decisionHandler(WKNavigationActionPolicyDownload);
        return;
    }

    [self emitEvent:@"navigation.allowed" payload:@{@"url": urlString}];
    decisionHandler(WKNavigationActionPolicyAllow);
}

- (void)webView:(WKWebView *)webView
    decidePolicyForNavigationResponse:(WKNavigationResponse *)navigationResponse
                       decisionHandler:(void (^)(WKNavigationResponsePolicy))decisionHandler {
    (void) webView;
    NSURL *responseURL = navigationResponse.response.URL;
    NSString *responseURLString = responseURL.absoluteString ?: @"";
    if (![responseURLString isEqualToString:@"about:blank"]) {
        char navigationReason[WV_BRIDGE_MAX_REASON] = "";
        if (!self.bridge || !wv_bridge_configured(self.bridge) ||
            !wv_bridge_check_url(self.bridge, responseURLString.UTF8String,
                                 WV_URL_NAVIGATION, navigationReason,
                                 sizeof(navigationReason))) {
            [self emitEvent:@"navigation.denied"
                   payload:@{@"url": responseURLString,
                             @"reason": wv_string(
                                 navigationReason[0] ? navigationReason
                                                    : "navigation policy is not configured")}];
            decisionHandler(WKNavigationResponsePolicyCancel);
            return;
        }
    }
    if (navigationResponse.canShowMIMEType) {
        decisionHandler(WKNavigationResponsePolicyAllow);
        return;
    }
    if (!self.bridge || !wv_bridge_configured(self.bridge)) {
        decisionHandler(WKNavigationResponsePolicyCancel);
        return;
    }
    char downloadReason[WV_BRIDGE_MAX_REASON] = "";
    if (!wv_bridge_check_download_url(self.bridge, responseURLString.UTF8String,
                                      downloadReason,
                                      sizeof(downloadReason))) {
        [self emitEvent:@"navigation.denied"
               payload:@{@"url": responseURLString,
                         @"reason": wv_string(downloadReason)}];
        decisionHandler(WKNavigationResponsePolicyCancel);
        return;
    }
    NSString *filename = responseURL.lastPathComponent;
    if (!filename.length) filename = @"download.bin";
    char path[WV_BRIDGE_MAX_PATH] = "";
    char reason[WV_BRIDGE_MAX_REASON] = "";
    if (!wv_bridge_resolve_file(self.bridge, WV_RESOLVE_DOWNLOAD,
                                filename.UTF8String, path, sizeof(path),
                                reason, sizeof(reason))) {
        [self emitEvent:@"navigation.denied"
               payload:@{@"url": navigationResponse.response.URL.absoluteString ?: @"",
                         @"reason": wv_string(reason)}];
        decisionHandler(WKNavigationResponsePolicyCancel);
        return;
    }
    decisionHandler(WKNavigationResponsePolicyDownload);
}

- (nullable WKWebView *)webView:(WKWebView *)webView
    createWebViewWithConfiguration:(WKWebViewConfiguration *)configuration
               forNavigationAction:(WKNavigationAction *)navigationAction
                    windowFeatures:(WKWindowFeatures *)windowFeatures {
    (void) webView;
    (void) configuration;
    (void) windowFeatures;
    [self openExternalURL:navigationAction.request.URL];
    return nil;
}

- (void)webView:(WKWebView *)webView
    requestMediaCapturePermissionForOrigin:(WKSecurityOrigin *)origin
    initiatedByFrame:(WKFrameInfo *)frame
                   type:(WKMediaCaptureType)type
        decisionHandler:(void (^)(WKPermissionDecision))decisionHandler {
    (void) webView;
    (void) frame;
    NSString *permission = nil;
    if (type == WKMediaCaptureTypeCamera) {
        permission = @"camera";
    } else if (type == WKMediaCaptureTypeMicrophone) {
        permission = @"microphone";
    } else {
        permission = @"camera";
    }
    if (!self.bridge || !wv_bridge_check_permission(self.bridge,
                                                     permission.UTF8String) ||
        (type == WKMediaCaptureTypeCameraAndMicrophone &&
         !wv_bridge_check_permission(self.bridge, "microphone"))) {
        NSString *names = type == WKMediaCaptureTypeCameraAndMicrophone
            ? @"camera,microphone" : permission;
        [self emitEvent:@"permission.decided"
               payload:@{@"permission": names, @"decision": @"deny"}];
        decisionHandler(WKPermissionDecisionDeny);
        return;
    }
    [self emitEvent:@"permission.decided"
           payload:@{@"permission": permission, @"decision": @"allow"}];
    decisionHandler(WKPermissionDecisionGrant);
}

- (void)webView:(WKWebView *)webView
    navigationAction:(WKNavigationAction *)navigationAction
    didBecomeDownload:(WKDownload *)download {
    (void) webView;
    (void) navigationAction;
    download.delegate = self;
    NSValue *key = wv_download_key(download);
    NSString *downloadId = [NSString stringWithFormat:@"wk-%lld",
                            (long long) (NSDate.date.timeIntervalSince1970 * 1000)];
    self.webKitDownloadIds[key] = downloadId;
    self.webKitDownloads[downloadId] = download;
    self.webKitDownloadBytes[key] = @(0);
    self.webKitDownloadTotals[key] = @(0);
}

- (void)webView:(WKWebView *)webView
    navigationResponse:(WKNavigationResponse *)navigationResponse
    didBecomeDownload:(WKDownload *)download {
    (void) webView;
    (void) navigationResponse;
    download.delegate = self;
    NSValue *key = wv_download_key(download);
    NSString *downloadId = [NSString stringWithFormat:@"wk-%lld",
                            (long long) (NSDate.date.timeIntervalSince1970 * 1000)];
    self.webKitDownloadIds[key] = downloadId;
    self.webKitDownloads[downloadId] = download;
    self.webKitDownloadBytes[key] = @(0);
    self.webKitDownloadTotals[key] = @(0);
}

- (void)download:(WKDownload *)download
    willPerformHTTPRedirection:(NSHTTPURLResponse *)response
    newRequest:(NSURLRequest *)request
    decisionHandler:(void (^)(WKDownloadRedirectPolicy))decisionHandler {
    (void) response;
    NSString *urlString = request.URL.absoluteString ?: @"";
    char reason[WV_BRIDGE_MAX_REASON] = "";
    if (!wv_bridge_check_url(self.bridge, urlString.UTF8String,
                             WV_URL_DOWNLOAD, reason, sizeof(reason))) {
        [self emitEvent:@"download.error"
               payload:@{@"downloadId": self.webKitDownloadIds[wv_download_key(download)] ?: @"",
                         @"code": @"REDIRECT_REJECTED",
                         @"message": wv_string(reason)}];
        decisionHandler(WKDownloadRedirectPolicyCancel);
        return;
    }
    decisionHandler(WKDownloadRedirectPolicyAllow);
}

- (void)downloadDidFinish:(WKDownload *)download {
    NSValue *key = wv_download_key(download);
    NSString *downloadId = self.webKitDownloadIds[key];
    NSString *path = self.webKitDownloadPaths[key];
    if (!downloadId) return;
    if ([self.finishedDownloads containsObject:downloadId]) return;
    [self.finishedDownloads addObject:downloadId];
    NSNumber *bytes = @(0);
    if (path) {
        NSDictionary *attributes =
            [[NSFileManager defaultManager] attributesOfItemAtPath:path
                                                            error:nil];
        bytes = attributes[NSFileSize] ?: @(0);
        long long maxBytes = wv_bridge_max_download_bytes(self.bridge);
        if (maxBytes > 0 && bytes.longLongValue > maxBytes) {
            [self emitEvent:@"download.error"
                   payload:@{@"downloadId": downloadId,
                             @"code": @"DOWNLOAD_TOO_LARGE",
                             @"message": @"downloaded file exceeds maxBytes"}];
        } else {
            [self emitEvent:@"download.completed"
                   payload:@{@"downloadId": downloadId,
                             @"path": path,
                             @"bytes": bytes}];
        }
    }
    [self.webKitDownloads removeObjectForKey:downloadId];
    [self.webKitDownloadIds removeObjectForKey:key];
    [self.webKitDownloadPaths removeObjectForKey:key];
    [self.webKitDownloadBytes removeObjectForKey:key];
    [self.webKitDownloadTotals removeObjectForKey:key];
}

- (void)download:(WKDownload *)download
    didFailWithError:(NSError *)error
           resumeData:(NSData *)resumeData {
    (void) resumeData;
    NSValue *key = wv_download_key(download);
    NSString *downloadId = self.webKitDownloadIds[key];
    if (!downloadId || [self.finishedDownloads containsObject:downloadId]) return;
    [self.finishedDownloads addObject:downloadId];
    if ([self.cancelledDownloads containsObject:downloadId]) {
        [self emitEvent:@"download.cancelled" payload:@{@"downloadId": downloadId}];
    } else {
        [self emitEvent:@"download.error"
               payload:@{@"downloadId": downloadId,
                         @"code": @"DOWNLOAD_FAILED",
                         @"message": error.localizedDescription ?: @"download failed"}];
    }
    [self.webKitDownloads removeObjectForKey:downloadId];
    [self.webKitDownloadIds removeObjectForKey:key];
    [self.webKitDownloadPaths removeObjectForKey:key];
    [self.webKitDownloadBytes removeObjectForKey:key];
    [self.webKitDownloadTotals removeObjectForKey:key];
}

@end

@implementation NaxUIWebView

- (instancetype)initWithFrame:(NSRect)frame
                configuration:(WKWebViewConfiguration *)configuration {
    self = [super initWithFrame:frame configuration:configuration];
    if (self) {
        [self registerForDraggedTypes:@[NSPasteboardTypeFileURL]];
    }
    return self;
}

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    (void) sender;
    return NSDragOperationCopy;
}

- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)sender {
    (void) sender;
    return NSDragOperationCopy;
}

- (BOOL)prepareForDragOperation:(id<NSDraggingInfo>)sender {
    (void) sender;
    return YES;
}

- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    NSPasteboard *pasteboard = sender.draggingPasteboard;
    NSArray<NSURL *> *urls = [pasteboard readObjectsForClasses:@[[NSURL class]]
                                                       options:@{
        NSPasteboardURLReadingFileURLsOnlyKey: @YES
    }];
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    for (NSURL *url in urls) {
        if (url.isFileURL && url.path.length) {
            [paths addObject:url.path];
        }
    }
    if (paths.count == 0) return NO;
    [self.naxuiHost deliverDropPaths:paths];
    return YES;
}

- (void)concludeDragOperation:(id<NSDraggingInfo>)sender {
    (void) sender;
}

@end

@implementation NaxUIURLSchemeHandler

- (void)webView:(WKWebView *)webView
    startURLSchemeTask:(id<WKURLSchemeTask>)urlSchemeTask {
    (void) webView;
    NaxUIWebViewHost *owner = self.owner;
    if (!owner || !self.scheme) {
        NSError *error = [NSError errorWithDomain:@"NaxUIWebView"
                                             code:3
                                         userInfo:@{NSLocalizedDescriptionKey:
                                                        @"protocol owner is unavailable"}];
        [urlSchemeTask didFailWithError:error];
        return;
    }
    [owner handleSchemeTask:urlSchemeTask scheme:self.scheme];
}

- (void)webView:(WKWebView *)webView
    stopURLSchemeTask:(id<WKURLSchemeTask>)urlSchemeTask {
    (void) webView;
    [self.owner markSchemeTaskStopped:urlSchemeTask];
}

@end

@implementation NaxUIWebMessageHandler

- (void)userContentController:(WKUserContentController *)userContentController
      didReceiveScriptMessage:(WKScriptMessage *)message {
    (void) userContentController;
    NaxUIWebViewHost *owner = self.owner;
    if (!owner || ![message.name isEqualToString:@"naxui"]) return;
    id body = message.body;
    NSString *text = nil;
    if ([body isKindOfClass:[NSString class]]) {
        text = body;
    } else if (!body || [body isKindOfClass:[NSNull class]]) {
        text = @"";
    } else if ([body isKindOfClass:[NSDictionary class]] ||
               [body isKindOfClass:[NSArray class]]) {
        text = wv_json_object(body);
        if (!text) text = @"";
    } else {
        text = [NSString stringWithFormat:@"%@", body];
    }
    if (!owner.bridge || !text.length) {
        [owner pushPageMessage:text];
        return;
    }
    char error[WV_BRIDGE_MAX_REASON] = "";
    wv_receive_result result =
        wv_bridge_receive(owner.bridge, text.UTF8String, strlen(text.UTF8String),
                          error, sizeof(error));
    if (result == WV_RECEIVE_LEGACY) {
        [owner pushPageMessage:text];
        return;
    }
    if (result == WV_RECEIVE_REJECTED) {
        owner.diagnosticText = wv_string(error[0] ? error : "typed message rejected");
        wv_set_diagnostic(owner.diagnosticText);
        [owner flushTypedOutbound];
        return;
    }
    [owner processNativeRequests];
    [owner flushTypedOutbound];
}

@end

static NaxUIWebViewHost *wv_host(webview_t *handle) {
    if (!handle) return nil;
    return (__bridge NaxUIWebViewHost *) (void *) handle;
}

static void wv_pump_events(NSTimeInterval wait) {
    if (![NSThread isMainThread]) return;
    @autoreleasepool {
        NSDate *until = wait > 0
            ? [NSDate dateWithTimeIntervalSinceNow:wait]
            : [NSDate distantPast];
        int guard = 0;
        while (guard < 64) {
            NSEvent *event = [NSApplication.sharedApplication
                nextEventMatchingMask:NSEventMaskAny
                            untilDate:until
                               inMode:NSDefaultRunLoopMode
                              dequeue:YES];
            if (!event) break;
            [NSApplication.sharedApplication sendEvent:event];
            guard += 1;
            until = [NSDate distantPast];
        }
        int loop_guard = 0;
        while (loop_guard < 8) {
            BOOL ran = [[NSRunLoop currentRunLoop]
                runMode:NSDefaultRunLoopMode
                beforeDate:[NSDate distantPast]];
            if (!ran) break;
            loop_guard += 1;
        }
    }
}

int webview_available(void) {
    wv_probe_runtime();
    return g_runtime_ok ? 1 : 0;
}

const char *webview_diagnostic(void) {
    wv_probe_runtime();
    return g_diagnostic;
}

webview_t *webview_create(int debug, void *parent) {
    (void) debug;
    (void) parent;
    wv_probe_runtime();
    if (!g_runtime_ok) return NULL;
    if (![NSThread isMainThread]) {
        wv_set_diagnostic(
            @"WKWebView window creation must run on the process main thread.");
        return NULL;
    }

    @autoreleasepool {
        NaxUIWebViewHost *host = [[NaxUIWebViewHost alloc] init];
        if (![host openWithTitle:@"NaxUI" width:800 height:600]) {
            if (host.diagnosticText.length) {
                wv_set_diagnostic(host.diagnosticText);
            }
            [host teardown];
            return NULL;
        }
        void *bridge = (__bridge_retained void *) host;
        return (webview_t *) bridge;
    }
}

webview_t *webview_create_with_policy(int debug, void *parent,
                                      const char *policy) {
    (void) debug;
    (void) parent;
    wv_probe_runtime();
    if (!g_runtime_ok) return NULL;
    if (![NSThread isMainThread]) {
        wv_set_diagnostic(
            @"WKWebView window creation must run on the process main thread.");
        return NULL;
    }
    if (!policy) {
        wv_set_diagnostic(@"WebView policy JSON is required");
        return NULL;
    }

    @autoreleasepool {
        NaxUIWebViewHost *host = [[NaxUIWebViewHost alloc] init];
        host.bridge = wv_bridge_new();
        if (!host.bridge) {
            wv_set_diagnostic(@"could not allocate the WebView bridge");
            return NULL;
        }
        wv_bridge_set_platform(host.bridge, "macos");
        char error[WV_BRIDGE_MAX_REASON] = "";
        if (!wv_bridge_configure(host.bridge, policy, error, sizeof(error))) {
            NSString *message = [NSString stringWithFormat:
                @"WebView policy rejected: %s",
                error[0] ? error : "invalid policy"];
            host.diagnosticText = message;
            wv_set_diagnostic(message);
            [host teardown];
            return NULL;
        }
        if (![host openWithTitle:@"NaxUI" width:800 height:600]) {
            if (host.diagnosticText.length) {
                wv_set_diagnostic(host.diagnosticText);
            }
            [host teardown];
            return NULL;
        }
        void *bridge = (__bridge_retained void *) host;
        return (webview_t *) bridge;
    }
}

void webview_destroy(webview_t *handle) {
    if (!handle) return;
    NaxUIWebViewHost *host =
        (__bridge_transfer NaxUIWebViewHost *) (void *) handle;
    if ([NSThread isMainThread]) {
        [host teardown];
    } else {
        dispatch_sync(dispatch_get_main_queue(), ^{
            [host teardown];
        });
    }
}

void webview_run(webview_t *handle) {
    NaxUIWebViewHost *host = wv_host(handle);
    if (!host || ![NSThread isMainThread]) return;
    while (!host.destroyed && !host.terminated && host.window &&
           host.window.isVisible) {
        wv_pump_events(0.01);
    }
}

void webview_terminate(webview_t *handle) {
    NaxUIWebViewHost *host = wv_host(handle);
    if (!host) return;
    if ([NSThread isMainThread]) {
        [host terminateRunLoop];
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            [host terminateRunLoop];
        });
    }
}

void webview_set_title(webview_t *handle, const char *title) {
    NaxUIWebViewHost *host = wv_host(handle);
    if (!host || !title) return;
    NSString *value = wv_string(title);
    if ([NSThread isMainThread]) {
        [host setTitleText:value];
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            [host setTitleText:value];
        });
    }
}

void webview_set_size(webview_t *handle, int width, int height, int hint) {
    (void) hint;
    NaxUIWebViewHost *host = wv_host(handle);
    if (!host) return;
    if ([NSThread isMainThread]) {
        [host setContentSizeWidth:width height:height];
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            [host setContentSizeWidth:width height:height];
        });
    }
}

void webview_set_html(webview_t *handle, const char *html) {
    NaxUIWebViewHost *host = wv_host(handle);
    if (!host || !html) return;
    NSString *value = wv_string(html);
    if ([NSThread isMainThread]) {
        [host loadHTML:value];
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            [host loadHTML:value];
        });
    }
}

void webview_navigate(webview_t *handle, const char *url) {
    NaxUIWebViewHost *host = wv_host(handle);
    if (!host || !url) return;
    NSString *value = wv_string(url);
    if ([NSThread isMainThread]) {
        [host navigateTo:value];
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            [host navigateTo:value];
        });
    }
}

void webview_eval(webview_t *handle, const char *javascript) {
    NaxUIWebViewHost *host = wv_host(handle);
    if (!host || !javascript) return;
    NSString *value = wv_string(javascript);
    if ([NSThread isMainThread]) {
        [host evaluate:value];
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            [host evaluate:value];
        });
    }
}

void webview_pump(webview_t *handle) {
    NaxUIWebViewHost *host = wv_host(handle);
    wv_pump_events(0);
    if (!host || host.destroyed) return;
    [host processNativeRequests];
    [host flushTypedOutbound];
}

const char *webview_poll_message(webview_t *handle) {
    NaxUIWebViewHost *host = wv_host(handle);
    if (!host || host.destroyed) return NULL;
    return [host pollPageMessage];
}

void webview_post(webview_t *handle, const char *text) {
    NaxUIWebViewHost *host = wv_host(handle);
    if (!host || !text) return;
    NSString *message = wv_string(text);
    if ([NSThread isMainThread]) {
        [host enqueueNativeMessage:message];
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            [host enqueueNativeMessage:message];
        });
    }
}

int webview_configure_policy(webview_t *handle, const char *policy) {
    NaxUIWebViewHost *host = wv_host(handle);
    if (!host || !host.bridge || !policy) return 0;
    char error[WV_BRIDGE_MAX_REASON] = "";
    wv_bridge *candidate = wv_bridge_new();
    if (!candidate) {
        wv_set_diagnostic(@"could not allocate the WebView policy candidate");
        return 0;
    }
    wv_bridge_set_platform(candidate, "macos");
    if (!wv_bridge_configure(candidate, policy, error, sizeof(error))) {
        wv_bridge_free(candidate);
        NSString *message = [NSString stringWithFormat:
            @"WebView policy rejected: %s",
            error[0] ? error : "invalid policy"];
        host.diagnosticText = message;
        wv_set_diagnostic(message);
        return 0;
    }
    if (host.webView && wv_bridge_protocol_count(candidate) > 0) {
        wv_bridge_free(candidate);
        NSString *message =
            @"custom protocol schemes must be configured before WKWebView creation";
        host.diagnosticText = message;
        wv_set_diagnostic(message);
        return 0;
    }
    int configured = wv_bridge_configure(host.bridge, policy, error,
                                         sizeof(error));
    wv_bridge_free(candidate);
    if (!configured) {
        NSString *message = [NSString stringWithFormat:
            @"WebView policy rejected: %s",
            error[0] ? error : "invalid policy"];
        host.diagnosticText = message;
        wv_set_diagnostic(message);
        return 0;
    }
    return 1;
}

const char *webview_policy_error(webview_t *handle) {
    NaxUIWebViewHost *host = wv_host(handle);
    if (!host) return "no WebView handle";
    if (host.diagnosticText.length) return host.diagnosticText.UTF8String;
    if (!host.bridge) return "WebView bridge is not initialized";
    return wv_bridge_config_error(host.bridge);
}

const char *webview_poll_request(webview_t *handle) {
    NaxUIWebViewHost *host = wv_host(handle);
    if (!host) return "";
    return [host pollHostRequest];
}

const char *webview_poll_event(webview_t *handle) {
    NaxUIWebViewHost *host = wv_host(handle);
    if (!host) return "";
    return [host pollNativeEvent];
}

int webview_respond_ok(webview_t *handle, const char *id,
                       const char *result_json) {
    NaxUIWebViewHost *host = wv_host(handle);
    if (!host || !host.bridge || !id || !result_json) return -1;
    char error[WV_BRIDGE_MAX_REASON] = "";
    int rc = wv_bridge_respond_ok(host.bridge, id, result_json,
                                  error, sizeof(error));
    if (rc == 0) [host flushTypedOutbound];
    return rc;
}

int webview_respond_error(webview_t *handle, const char *id,
                          const char *code, const char *message) {
    NaxUIWebViewHost *host = wv_host(handle);
    if (!host || !host.bridge || !id) return -1;
    int rc = wv_bridge_respond_error(host.bridge, id, code, message);
    if (rc == 0) [host flushTypedOutbound];
    return rc;
}

int webview_subscribe(webview_t *handle, const char *event) {
    NaxUIWebViewHost *host = wv_host(handle);
    if (!host || !host.bridge) return 0;
    return wv_bridge_subscribe_native(host.bridge, event) ? 1 : 0;
}

int webview_unsubscribe(webview_t *handle, const char *event) {
    NaxUIWebViewHost *host = wv_host(handle);
    if (!host || !host.bridge) return 0;
    return wv_bridge_unsubscribe_native(host.bridge, event) ? 1 : 0;
}

int webview_emit(webview_t *handle, const char *event,
                 const char *payload_json) {
    NaxUIWebViewHost *host = wv_host(handle);
    if (!host || !host.bridge) return 0;
    int ready = wv_bridge_emit(host.bridge, event, payload_json) ? 1 : 0;
    [host flushTypedOutbound];
    return ready;
}

const char *webview_last_error(webview_t *handle) {
    NaxUIWebViewHost *host = wv_host(handle);
    if (!host || !host.bridge) return "";
    return wv_bridge_last_error(host.bridge);
}

int webview_deliver_drop_paths(webview_t *handle, const char *paths_json) {
    NaxUIWebViewHost *host = wv_host(handle);
    if (!host || !host.bridge || !paths_json) return 0;
    int ok = wv_bridge_deliver_drop_paths(host.bridge, paths_json) ? 1 : 0;
    [host flushTypedOutbound];
    return ok;
}

int webview_ready(webview_t *handle) {
    NaxUIWebViewHost *host = wv_host(handle);
    if (!host || host.destroyed) return 0;
    return host.ready && host.webView && host.window && host.window.isVisible
        ? 1 : 0;
}

const char *webview_last_eval(webview_t *handle) {
    NaxUIWebViewHost *host = wv_host(handle);
    if (!host || host.destroyed) return "";
    return [host lastEval];
}

int webview_window_visible(webview_t *handle) {
    NaxUIWebViewHost *host = wv_host(handle);
    if (!host || host.destroyed || !host.window) return 0;
    return host.window.isVisible && host.window.windowNumber > 0 ? 1 : 0;
}
