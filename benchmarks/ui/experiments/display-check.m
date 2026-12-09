#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <CoreVideo/CoreVideo.h>
#include <stdatomic.h>

static atomic_int calls;
static CVReturn display_tick(CVDisplayLinkRef link, const CVTimeStamp *now,
                             const CVTimeStamp *output, CVOptionFlags in_flags,
                             CVOptionFlags *out_flags, void *context) {
    atomic_fetch_add(&calls, 1);
    return kCVReturnSuccess;
}

int main(void) {
    @autoreleasepool {
        CGDirectDisplayID display = CGMainDisplayID();
        NSDictionary *session = CFBridgingRelease(CGSessionCopyCurrentDictionary());
        printf("display ID=%u active=%d online=%d asleep=%d %zux%zu\n", display,
               CGDisplayIsActive(display), CGDisplayIsOnline(display), CGDisplayIsAsleep(display),
               CGDisplayPixelsWide(display), CGDisplayPixelsHigh(display));
        for (NSString *key in @[@"CGSSessionScreenIsLocked", @"kCGSSessionOnConsoleKey", @"kCGSessionLoginDoneKey"]) {
            printf("%s=%s\n", key.UTF8String, [[session objectForKey:key] description].UTF8String);
        }
        CVDisplayLinkRef link = NULL;
        CVReturn status = CVDisplayLinkCreateWithCGDisplay(display, &link);
        printf("CVDisplayLink create=%d\n", status);
        if (link) {
            printf("CVDisplayLink callback=%d start=%d\n", CVDisplayLinkSetOutputCallback(link, display_tick, NULL), 0);
            status = CVDisplayLinkStart(link);
            [NSThread sleepForTimeInterval:1];
            printf("CVDisplayLink start=%d ticks=%d\n", status, atomic_load(&calls));
            CVDisplayLinkStop(link);
            CVDisplayLinkRelease(link);
        }
    }
}
