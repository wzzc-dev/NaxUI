#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

int main(int argc, const char **argv) {
    @autoreleasepool {
        if (argc != 2) return 2;
        const int pid = atoi(argv[1]);
        NSArray<NSDictionary *> *windows = CFBridgingRelease(CGWindowListCopyWindowInfo(
            kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID));
        NSNumber *chosen = nil;
        CGRect bounds = CGRectZero;
        for (NSDictionary *window in windows) {
            if ([window[(id)kCGWindowOwnerPID] intValue] != pid ||
                [window[(id)kCGWindowLayer] intValue] != 0) continue;
            CGRect candidate;
            if (!CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)window[(id)kCGWindowBounds],
                                                         &candidate)) continue;
            if (CGRectGetWidth(candidate) * CGRectGetHeight(candidate) <=
                CGRectGetWidth(bounds) * CGRectGetHeight(bounds)) continue;
            chosen = window[(id)kCGWindowNumber];
            bounds = candidate;
        }
        if (!chosen) return 1;
        printf("%u %.0f %.0f\n", chosen.unsignedIntValue, CGRectGetWidth(bounds), CGRectGetHeight(bounds));
    }
    return 0;
}
