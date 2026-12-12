// Real macOS HID keyboard event injector for the Aqua smoke tests.
//
// The helper checks Accessibility and Screen Recording up front. It posts
// keyboard events through the HID event tap so the application exercises the
// same path as physical input instead of delivering synthetic NSEvents
// in-process.

#import <ApplicationServices/ApplicationServices.h>
#import <CoreGraphics/CoreGraphics.h>

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

static void usage(const char *program) {
    fprintf(stderr,
            "usage: %s check\n"
            "       %s key <keycode> [flags=shift,ctrl,alt,meta] "
            "[repeat=0|1]\n",
            program, program);
}

static int permission_status(int *accessibility, int *screen_capture) {
    *accessibility = AXIsProcessTrusted() ? 1 : 0;
    *screen_capture = 1;
    if (__builtin_available(macOS 10.15, *)) {
        *screen_capture = CGPreflightScreenCaptureAccess() ? 1 : 0;
    }
    return *accessibility && *screen_capture;
}

static void print_permissions(const char *tag, int accessibility,
                              int screen_capture) {
    printf("%s accessibility=%d screen_capture=%d trusted=%d\n", tag,
           accessibility, screen_capture,
           accessibility && screen_capture ? 1 : 0);
    fflush(stdout);
}

static int parse_flags(const char *text, CGEventFlags *flags) {
    char buffer[256];
    char *save = NULL;
    char *token;
    size_t length = strlen(text);
    if (length == 0 || length >= sizeof(buffer)) return 0;
    memcpy(buffer, text, length + 1);
    for (token = strtok_r(buffer, ",+|", &save);
         token != NULL;
         token = strtok_r(NULL, ",+|", &save)) {
        if (strcmp(token, "shift") == 0) {
            *flags |= kCGEventFlagMaskShift;
        } else if (strcmp(token, "ctrl") == 0 ||
                   strcmp(token, "control") == 0) {
            *flags |= kCGEventFlagMaskControl;
        } else if (strcmp(token, "alt") == 0 ||
                   strcmp(token, "option") == 0) {
            *flags |= kCGEventFlagMaskAlternate;
        } else if (strcmp(token, "meta") == 0 ||
                   strcmp(token, "cmd") == 0 ||
                   strcmp(token, "command") == 0) {
            *flags |= kCGEventFlagMaskCommand;
        } else {
            return 0;
        }
    }
    return 1;
}

static int post_key(CGKeyCode keycode, CGEventFlags flags, int repeat,
                    int down) {
    CGEventRef event = CGEventCreateKeyboardEvent(NULL, keycode, down);
    if (!event) return 0;
    CGEventSetFlags(event, flags);
    if (repeat) {
        CGEventSetIntegerValueField(event, kCGKeyboardEventAutorepeat, 1);
    }
    CGEventPost(kCGHIDEventTap, event);
    CFRelease(event);
    return 1;
}

static void pause_events(void) {
    struct timespec pause;
    pause.tv_sec = 0;
    pause.tv_nsec = 20000000L;
    nanosleep(&pause, NULL);
}

int main(int argc, char **argv) {
    int accessibility = 0;
    int screen_capture = 0;
    if (argc < 2) {
        usage(argv[0]);
        return 2;
    }
    if (strcmp(argv[1], "check") == 0) {
        if (argc != 2) {
            usage(argv[0]);
            return 2;
        }
        int trusted = permission_status(&accessibility, &screen_capture);
        print_permissions("key-inject-check", accessibility, screen_capture);
        return trusted ? 0 : 3;
    }
    if (strcmp(argv[1], "key") == 0) {
        char *end = NULL;
        unsigned long parsed_keycode;
        CGKeyCode keycode;
        CGEventFlags flags = 0;
        int repeat = 0;
        int events = 2;
        int index;
        if (argc < 3 || argc > 5) {
            usage(argv[0]);
            return 2;
        }
        parsed_keycode = strtoul(argv[2], &end, 10);
        if (end == argv[2] || *end != '\0' || parsed_keycode > 0xffffUL) {
            fprintf(stderr, "key-inject: invalid keycode '%s'\n", argv[2]);
            return 2;
        }
        keycode = (CGKeyCode) parsed_keycode;
        for (index = 3; index < argc; index++) {
            if (strncmp(argv[index], "flags=", 6) == 0) {
                if (!parse_flags(argv[index] + 6, &flags)) {
                    fprintf(stderr, "key-inject: invalid flags '%s'\n",
                            argv[index] + 6);
                    return 2;
                }
            } else if (strncmp(argv[index], "repeat=", 7) == 0) {
                if (strcmp(argv[index] + 7, "0") == 0) {
                    repeat = 0;
                } else if (strcmp(argv[index] + 7, "1") == 0) {
                    repeat = 1;
                } else {
                    fprintf(stderr, "key-inject: invalid repeat '%s'\n",
                            argv[index] + 7);
                    return 2;
                }
            } else {
                fprintf(stderr, "key-inject: unknown argument '%s'\n",
                        argv[index]);
                usage(argv[0]);
                return 2;
            }
        }
        if (!permission_status(&accessibility, &screen_capture)) {
            print_permissions("key-inject-permissions", accessibility,
                              screen_capture);
            fprintf(stderr,
                    "key-inject: Accessibility and Screen Recording must be "
                    "granted before real HID input can run\n");
            return 3;
        }
        if (!post_key(keycode, flags, 0, 1)) {
            fprintf(stderr, "key-inject: could not create key-down event\n");
            return 2;
        }
        pause_events();
        if (repeat) {
            if (!post_key(keycode, flags, 1, 1)) {
                fprintf(stderr,
                        "key-inject: could not create autorepeat event\n");
                return 2;
            }
            pause_events();
            events = 3;
        }
        if (!post_key(keycode, flags, 0, 0)) {
            fprintf(stderr, "key-inject: could not create key-up event\n");
            return 2;
        }
        printf("key-inject keycode=%lu flags=0x%llx repeat=%d events=%d "
               "accessibility=%d screen_capture=%d\n",
               parsed_keycode, (unsigned long long) flags, repeat, events,
               accessibility, screen_capture);
        fflush(stdout);
        return 0;
    }
    usage(argv[0]);
    return 2;
}
