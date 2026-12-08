#import <Foundation/Foundation.h>
#import <ApplicationServices/ApplicationServices.h>

static CFStringRef const NaxAXFrameAttribute = CFSTR("AXFrame");

static id nax_ax_value(CFTypeRef value);
static NSDictionary *nax_ax_node(AXUIElementRef element, NSInteger depth,
                                 NSMutableSet *seen);

static NSArray *nax_ax_array(AXUIElementRef element, CFStringRef attribute) {
    CFArrayRef values = NULL;
    AXError error = AXUIElementCopyAttributeValues(element, attribute, 0, 512,
                                                  &values);
    if (error == kAXErrorSuccess && values) {
        return CFBridgingRelease(values);
    }
    CFTypeRef value = NULL;
    if (AXUIElementCopyAttributeValue(element, attribute, &value) !=
            kAXErrorSuccess ||
        !value) {
        return @[];
    }
    NSArray *array = nil;
    if (CFGetTypeID(value) == CFArrayGetTypeID()) {
        array = CFBridgingRelease(value);
    } else {
        CFRelease(value);
    }
    return array ?: @[];
}

static id nax_ax_attribute(AXUIElementRef element, CFStringRef attribute) {
    CFTypeRef value = NULL;
    if (AXUIElementCopyAttributeValue(element, attribute, &value) !=
            kAXErrorSuccess ||
        !value) {
        return nil;
    }
    return nax_ax_value(value);
}

static id nax_ax_value(CFTypeRef value) {
    if (!value) return nil;
    CFTypeID type = CFGetTypeID(value);
    if (type == CFStringGetTypeID() || type == CFNumberGetTypeID() ||
        type == CFBooleanGetTypeID()) {
        return CFBridgingRelease(value);
    }
    if (type == AXUIElementGetTypeID()) {
        AXUIElementRef element = (AXUIElementRef) value;
        NSString *role = nax_ax_attribute(element, kAXRoleAttribute);
        NSString *label = nax_ax_attribute(element, kAXDescriptionAttribute);
        NSString *title = nax_ax_attribute(element, kAXTitleAttribute);
        NSString *summary = [NSString
            stringWithFormat:@"AXElement(role=%@, label=%@, title=%@)",
            role ?: @"", label ?: @"", title ?: @""];
        CFRelease(value);
        return summary;
    }
    if (type == AXValueGetTypeID()) {
        AXValueRef ax_value = (AXValueRef) value;
        AXValueType value_type = AXValueGetType(ax_value);
        NSMutableDictionary *out = [@{
            @"type" : @(value_type),
        } mutableCopy];
        if (value_type == kAXValueCGPointType) {
            CGPoint point = CGPointZero;
            if (AXValueGetValue(ax_value, kAXValueCGPointType, &point)) {
                out[@"x"] = @(point.x);
                out[@"y"] = @(point.y);
            }
        } else if (value_type == kAXValueCGSizeType) {
            CGSize size = CGSizeZero;
            if (AXValueGetValue(ax_value, kAXValueCGSizeType, &size)) {
                out[@"w"] = @(size.width);
                out[@"h"] = @(size.height);
            }
        } else if (value_type == kAXValueCGRectType) {
            CGRect rect = CGRectZero;
            if (AXValueGetValue(ax_value, kAXValueCGRectType, &rect)) {
                out[@"x"] = @(rect.origin.x);
                out[@"y"] = @(rect.origin.y);
                out[@"w"] = @(rect.size.width);
                out[@"h"] = @(rect.size.height);
            }
        } else if (value_type == kAXValueCFRangeType) {
            CFRange range = CFRangeMake(0, 0);
            if (AXValueGetValue(ax_value, kAXValueCFRangeType, &range)) {
                out[@"location"] = @(range.location);
                out[@"length"] = @(range.length);
            }
        }
        CFRelease(value);
        return out;
    }
    NSString *description = [(__bridge id) value description];
    CFRelease(value);
    return description ?: @"";
}

static NSDictionary *nax_ax_node(AXUIElementRef element, NSInteger depth,
                                 NSMutableSet *seen) {
    NSMutableDictionary *node = [@{} mutableCopy];
    NSString *identifier = nax_ax_attribute(element, kAXIdentifierAttribute);
    NSString *seen_key = identifier.length > 0
                             ? [NSString stringWithFormat:@"id:%@", identifier]
                             : [NSString stringWithFormat:@"ptr:%p", element];
    if ([seen containsObject:seen_key] || depth > 24) {
        node[@"cycle"] = @YES;
        return node;
    }
    [seen addObject:seen_key];

    NSDictionary *attributes = @{
        @"role" : (__bridge NSString *) kAXRoleAttribute,
        @"subrole" : (__bridge NSString *) kAXSubroleAttribute,
        @"description" : (__bridge NSString *) kAXDescriptionAttribute,
        @"title" : (__bridge NSString *) kAXTitleAttribute,
        @"value" : (__bridge NSString *) kAXValueAttribute,
        @"placeholder" : (__bridge NSString *) kAXPlaceholderValueAttribute,
        @"help" : (__bridge NSString *) kAXHelpAttribute,
        @"identifier" : (__bridge NSString *) kAXIdentifierAttribute,
        @"enabled" : (__bridge NSString *) kAXEnabledAttribute,
        @"focused" : (__bridge NSString *) kAXFocusedAttribute,
        @"selected" : (__bridge NSString *) kAXSelectedAttribute,
        @"expanded" : (__bridge NSString *) kAXExpandedAttribute,
        @"min" : (__bridge NSString *) kAXMinValueAttribute,
        @"max" : (__bridge NSString *) kAXMaxValueAttribute,
        @"frame" : (__bridge NSString *) NaxAXFrameAttribute,
    };
    NSArray *keys = [[attributes allKeys]
        sortedArrayUsingSelector:@selector(compare:)];
    for (NSString *key in keys) {
        id value = nax_ax_attribute(element, (__bridge CFStringRef)
                                               attributes[key]);
        if (value) node[key] = value;
    }

    NSMutableArray *children = [@[] mutableCopy];
    for (id child in nax_ax_array(element, kAXChildrenAttribute)) {
        if (CFGetTypeID((__bridge CFTypeRef) child) != AXUIElementGetTypeID())
            continue;
        [children addObject:nax_ax_node((__bridge AXUIElementRef) child,
                                        depth + 1, seen)];
    }
    node[@"children"] = children;
    return node;
}

static NSDictionary *nax_ax_window_summary(AXUIElementRef window) {
    NSMutableDictionary *summary = [@{} mutableCopy];
    NSArray *keys = @[
        @"role", @"subrole", @"description", @"title", @"identifier", @"frame"
    ];
    NSDictionary *attributes = @{
        @"role" : (__bridge NSString *) kAXRoleAttribute,
        @"subrole" : (__bridge NSString *) kAXSubroleAttribute,
        @"description" : (__bridge NSString *) kAXDescriptionAttribute,
        @"title" : (__bridge NSString *) kAXTitleAttribute,
        @"identifier" : (__bridge NSString *) kAXIdentifierAttribute,
        @"frame" : (__bridge NSString *) NaxAXFrameAttribute,
    };
    for (NSString *key in keys) {
        id value = nax_ax_attribute(window, (__bridge CFStringRef)
                                              attributes[key]);
        if (value) summary[key] = value;
    }
    return summary;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc < 2) {
            fprintf(stderr, "usage: %s <pid> [window-title-needle]\n",
                    argv[0]);
            return 2;
        }
        pid_t pid = (pid_t) atoi(argv[1]);
        NSString *needle = argc >= 3
                               ? [NSString stringWithUTF8String:argv[2]]
                               : nil;
        AXUIElementRef application = AXUIElementCreateApplication(pid);
        AXUIElementSetMessagingTimeout(application, 5.0);

        NSMutableArray *windows = [@[] mutableCopy];
        AXUIElementRef selected = NULL;
        for (id value in nax_ax_array(application, kAXWindowsAttribute)) {
            if (CFGetTypeID((__bridge CFTypeRef) value) !=
                AXUIElementGetTypeID()) {
                continue;
            }
            AXUIElementRef window = (__bridge AXUIElementRef) value;
            NSDictionary *summary = nax_ax_window_summary(window);
            [windows addObject:summary];
            if (!selected) {
                selected = (AXUIElementRef) CFRetain(window);
            }
            NSString *title = summary[@"title"];
            if (needle.length > 0 && title &&
                [title containsString:needle]) {
                if (selected) CFRelease(selected);
                selected = (AXUIElementRef) CFRetain(window);
            }
        }

        NSMutableDictionary *root = [@{
            @"pid" : @(pid),
            @"trusted" : @(AXIsProcessTrusted()),
            @"windows" : windows,
        } mutableCopy];
        id focused = nax_ax_attribute(application, kAXFocusedUIElementAttribute);
        if (focused) root[@"focused"] = focused;
        if (selected) {
            NSMutableSet *seen = [NSMutableSet set];
            root[@"window"] = nax_ax_node(selected, 0, seen);
            CFTypeRef window_focused_value = NULL;
            if (AXUIElementCopyAttributeValue(
                    selected, kAXFocusedUIElementAttribute,
                    &window_focused_value) == kAXErrorSuccess &&
                window_focused_value) {
                if (CFGetTypeID(window_focused_value) ==
                    AXUIElementGetTypeID()) {
                    root[@"windowFocusedNode"] = nax_ax_node(
                        (AXUIElementRef) window_focused_value, 0,
                        [NSMutableSet set]);
                }
                CFRelease(window_focused_value);
            }
            CFTypeRef focused_value = NULL;
            if (AXUIElementCopyAttributeValue(
                    application, kAXFocusedUIElementAttribute,
                    &focused_value) == kAXErrorSuccess &&
                focused_value) {
                if (CFGetTypeID(focused_value) == AXUIElementGetTypeID()) {
                    root[@"focusedNode"] = nax_ax_node(
                        (AXUIElementRef) focused_value, 0,
                        [NSMutableSet set]);
                }
                CFRelease(focused_value);
            }
            CFRelease(selected);
        }
        CFRelease(application);

        NSError *error = nil;
        NSData *json = [NSJSONSerialization
            dataWithJSONObject:root
                       options:NSJSONWritingPrettyPrinted
                         error:&error];
        if (!json) {
            fprintf(stderr, "macos_ax_dump: JSON encode failed: %s\n",
                    error.localizedDescription.UTF8String);
            return 3;
        }
        fwrite(json.bytes, 1, json.length, stdout);
        fputc('\n', stdout);
    }
    return 0;
}
