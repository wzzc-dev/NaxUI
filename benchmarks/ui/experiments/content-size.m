#import <AppKit/AppKit.h>

static void check_window(int remaining) {
    for (NSWindow *window in NSApp.windows) {
        if (![window.title isEqualToString:@"Benchmark"] || !window.isVisible) continue;
        NSRect bounds = window.contentView.bounds;
        printf("content-bounds=%.0fx%.0f scale=%.1f\n", bounds.size.width, bounds.size.height,
               window.backingScaleFactor);
        fflush(stdout);
        return;
    }
    if (remaining > 0) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            check_window(remaining - 1);
        });
    }
}

__attribute__((constructor)) static void watch_content_bounds(void) {
    dispatch_async(dispatch_get_main_queue(), ^{ check_window(12); });
}
