// Minimal Cocoa/CoreGraphics helper for the macOS native smoke test.
// It finds the real on-screen NSWindow backing the running app and reports its
// CGWindow bounds, independently of the window ID printed by the backend.

#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static NSArray *window_list(CGWindowListOption options) {
    CFArrayRef list = CGWindowListCopyWindowInfo(options, kCGNullWindowID);
    return CFBridgingRelease(list);
}

static void print_window(NSDictionary *info) {
    NSNumber *number = info[(id) kCGWindowNumber];
    NSNumber *owner_pid = info[(id) kCGWindowOwnerPID];
    NSNumber *onscreen = info[(id) kCGWindowIsOnscreen];
    NSNumber *layer = info[(id) kCGWindowLayer];
    NSString *owner = info[(id) kCGWindowOwnerName];
    NSString *name = info[(id) kCGWindowName];
    CGRect bounds = CGRectZero;

    NSDictionary *bounds_info = info[(id) kCGWindowBounds];
    if (bounds_info) {
        CGRectMakeWithDictionaryRepresentation(
            (__bridge CFDictionaryRef) bounds_info, &bounds);
    }
    printf("window=%lld onscreen=%d pid=%d layer=%d "
           "bounds=%.0f,%.0f,%.0f,%.0f owner=%s title=%s\n",
           (long long) [number longLongValue],
           onscreen ? [onscreen boolValue] : 0,
           owner_pid ? [owner_pid intValue] : 0,
           layer ? [layer intValue] : 0,
           bounds.origin.x, bounds.origin.y, bounds.size.width,
           bounds.size.height,
           owner ? owner.UTF8String : "",
           name ? name.UTF8String : "");
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc < 2 ||
            (strcmp(argv[1], "frontmost") != 0 &&
             strcmp(argv[1], "screen") != 0 && argc < 3)) {
            fprintf(stderr,
                    "usage: %s <find|list|info|activate|frontmost|screen> "
                    "<pid|window-id> "
                    "[title-needle]\n",
                    argv[0]);
            return 2;
        }
        if (strcmp(argv[1], "screen") == 0) {
            NSArray<NSScreen *> *screens = NSScreen.screens;
            NSScreen *primary = screens.count > 0
                ? screens[0] : NSScreen.mainScreen;
            NSScreen *screen = primary;
            NSRect frame = screen.frame;
            NSRect primary_frame = primary.frame;
            NSRect visible = screen.visibleFrame;
            printf("screen frame=%.0f,%.0f,%.0f,%.0f "
                   "visible=%.0f,%.0f,%.0f,%.0f scale=%.0f\n",
                   frame.origin.x - primary_frame.origin.x,
                   primary_frame.origin.y + primary_frame.size.height -
                       (frame.origin.y + frame.size.height),
                   frame.size.width, frame.size.height,
                   visible.origin.x - primary_frame.origin.x,
                   primary_frame.origin.y + primary_frame.size.height -
                       (visible.origin.y + visible.size.height),
                   visible.size.width, visible.size.height,
                   screen.backingScaleFactor);
            return 0;
        }
        if (strcmp(argv[1], "list") == 0) {
            int pid = atoi(argv[2]);
            int found = 0;
            for (NSDictionary *info in window_list(
                     kCGWindowListOptionOnScreenOnly |
                     kCGWindowListExcludeDesktopElements)) {
                NSNumber *owner_pid = info[(id) kCGWindowOwnerPID];
                if (!owner_pid || [owner_pid intValue] != pid) continue;
                print_window(info);
                found = 1;
            }
            if (!found) {
                fprintf(stderr,
                        "macos_window_ctl: no on-screen windows for pid %d\n",
                        pid);
                return 3;
            }
            return 0;
        }
        if (strcmp(argv[1], "find") == 0) {
            int pid = atoi(argv[2]);
            const char *needle = argc >= 4 ? argv[3] : NULL;
            for (NSDictionary *info in window_list(
                     kCGWindowListOptionOnScreenOnly |
                     kCGWindowListExcludeDesktopElements)) {
                NSNumber *owner_pid = info[(id) kCGWindowOwnerPID];
                NSString *name = info[(id) kCGWindowName];
                if (!owner_pid || [owner_pid intValue] != pid) continue;
                if (needle && needle[0] &&
                    (!name ||
                     strstr(name.UTF8String, needle) == NULL)) {
                    continue;
                }
                print_window(info);
                return 0;
            }
            fprintf(stderr, "macos_window_ctl: no on-screen window for pid %d\n",
                    pid);
            return 3;
        }
        if (strcmp(argv[1], "info") == 0) {
            long long wanted = atoll(argv[2]);
            for (NSDictionary *info in window_list(kCGWindowListOptionAll)) {
                NSNumber *number = info[(id) kCGWindowNumber];
                if (number && [number longLongValue] == wanted) {
                    print_window(info);
                    return 0;
                }
            }
            fprintf(stderr, "macos_window_ctl: no window %lld\n", wanted);
            return 3;
        }
        if (strcmp(argv[1], "activate") == 0) {
            int pid = atoi(argv[2]);
            NSRunningApplication *application =
                [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
            if (!application) {
                fprintf(stderr,
                        "macos_window_ctl: no running application for pid %d\n",
                        pid);
                return 3;
            }
            if (![application activateWithOptions:
                    NSApplicationActivateAllWindows |
                    NSApplicationActivateIgnoringOtherApps]) {
                fprintf(stderr,
                        "macos_window_ctl: could not activate pid %d\n", pid);
                return 3;
            }
            printf("activated pid=%d name=%s\n", pid,
                   application.localizedName.UTF8String);
            return 0;
        }
        if (strcmp(argv[1], "frontmost") == 0) {
            NSRunningApplication *application =
                NSWorkspace.sharedWorkspace.frontmostApplication;
            if (!application) {
                fprintf(stderr, "macos_window_ctl: no frontmost application\n");
                return 3;
            }
            printf("frontmost=%d name=%s\n",
                   application.processIdentifier,
                   application.localizedName.UTF8String);
            return 0;
        }
        fprintf(stderr, "macos_window_ctl: unknown command %s\n", argv[1]);
        return 2;
    }
}
