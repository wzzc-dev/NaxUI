// macOS WKWebView carrier for NaxUI.
//
// The public surface is the same C ABI in webview/webview.n.  This file owns a
// real NSApplication/NSWindow + WKWebView lifecycle and never pretends a view
// exists when WebKit or the current Aqua session cannot provide one.

#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#import <WebKit/WebKit.h>

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define WV_MSG_MAX 4096
#define WV_MSG_QUEUE 32
#define WV_OUTBOUND_QUEUE 64
#define WV_DIAG_MAX 1024

typedef struct webview_s webview_t;

@class NaxUIWebViewHost;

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

@interface NaxUIWebMessageHandler : NSObject <WKScriptMessageHandler>
@property(nonatomic, weak) NaxUIWebViewHost *owner;
@end

@interface NaxUIWebViewHost : NSObject <NSWindowDelegate, WKNavigationDelegate>
@property(nonatomic, strong) NSWindow *window;
@property(nonatomic, strong) WKWebView *webView;
@property(nonatomic, strong) NaxUIWebMessageHandler *messageHandler;
@property(nonatomic, strong) NSMutableArray<NSString *> *outbound;
@property(nonatomic, copy) NSString *diagnosticText;
@property(nonatomic) BOOL ready;
@property(nonatomic) BOOL destroyed;
@property(nonatomic) BOOL terminated;
@property(nonatomic) BOOL pageLoaded;
@property(nonatomic) BOOL bridgeReady;
@property(nonatomic) BOOL flushing;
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
- (void)pushPageMessage:(NSString *)message;
- (const char *)pollPageMessage;
- (const char *)lastEval;
@end

@implementation NaxUIWebViewHost {
    char _messages[WV_MSG_QUEUE][WV_MSG_MAX];
    int _messageHead;
    int _messageTail;
    char _lastEval[WV_MSG_MAX];
}

static const char *INJECT_JS =
    "window.naxui = window.naxui || {};"
    "window.naxui.post = function(s){"
    "  window.webkit.messageHandlers.naxui.postMessage(String(s));"
    "};"
    "window.naxui.receive = window.naxui.receive || function(s){"
    "  window.dispatchEvent(new CustomEvent('naxui-message',{detail:String(s)}));"
    "};";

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
        _messageHead = 0;
        _messageTail = 0;
        _lastEval[0] = 0;

        prepare_application();
        NSApplication *app = [NSApplication sharedApplication];
        // An unbundled CLI can report NO here even though AppKit windows work;
        // the on-screen window check below is the real fail-closed gate.
        [app setActivationPolicy:NSApplicationActivationPolicyRegular];

        WKWebViewConfiguration *configuration =
            [[WKWebViewConfiguration alloc] init];
        WKUserContentController *controller =
            configuration.userContentController;
        self.messageHandler = [[NaxUIWebMessageHandler alloc] init];
        self.messageHandler.owner = self;
        [controller addScriptMessageHandler:self.messageHandler name:@"naxui"];

        WKUserScript *script =
            [[WKUserScript alloc] initWithSource:[NSString stringWithUTF8String:INJECT_JS]
                                      injectionTime:WKUserScriptInjectionTimeAtDocumentStart
                                   forMainFrameOnly:NO];
        [controller addUserScript:script];

        NSRect content_rect = NSMakeRect(0, 0, width, height);
        self.webView = [[WKWebView alloc] initWithFrame:content_rect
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
        [self.webView stopLoading];
    }
    if (self.window) {
        self.window.delegate = nil;
        [self.window orderOut:nil];
        [self.window close];
    }
    self.window = nil;
    self.webView = nil;
    [self.outbound removeAllObjects];
    self.outbound = nil;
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
    [self flushOutbound];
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
    } else {
        text = [NSString stringWithFormat:@"%@", body];
    }
    [owner pushPageMessage:text];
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
    (void) wv_host(handle);
    wv_pump_events(0);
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
