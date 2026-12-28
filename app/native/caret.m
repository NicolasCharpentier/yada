// Locates the caret through Accessibility, with fallbacks: exact caret, text marker (WebKit,
// Electron), focused field, focused window, pointer.
// Trials: src/system/trials/.
#import <AppKit/AppKit.h>
#include "bridge.h"

extern double yp_now(void);

// Longest wait of the UI loop. Past it, the target app is not responding: we carry on with the
// pointer and no field, so the text is copied instead of being lost.
static const double MAX_WAITING = 0.150;
static const float MESSAGE_DELAY = 0.25f;        // per question put to an app
static const double MAX_DURATION = 1.0;             // an abandoned search stops here

typedef NS_ENUM(int, Source) { CaretSource, MarkerSource, FieldSource, WindowSource, PointerSource };
static NSString *const NAMES[] = {@"caret", @"caret·web", @"field", @"window", @"mouse"};

@interface YsFinding : NSObject {
    @public CGRect rect;
    Source source;
}
@property NSString *app, *role;
@end
@implementation YsFinding
@end

// ---- Access to Accessibility ---------------------------------------------------------------
// Behind three pointers: the trials replace them with a made-up tree.
typedef struct {
    id (*attribute)(id element, NSString *name);
    id (*param)(id element, NSString *name, id value);
    BOOL (*activate)(id app);
} Access;

static _Thread_local double tLimit;

static id ax_attribute(id e, NSString *name) {
    CFTypeRef r = NULL;
    if (!e || yp_now() > tLimit) return nil;
    AXError err = AXUIElementCopyAttributeValue((__bridge AXUIElementRef)e, (__bridge CFStringRef)name, &r);
    id v = CFBridgingRelease(r);
    return err ? nil : v;
}
static id ax_param(id e, NSString *name, id p) {
    CFTypeRef r = NULL;
    if (!e || !p || yp_now() > tLimit) return nil;
    AXError err = AXUIElementCopyParameterizedAttributeValue((__bridge AXUIElementRef)e, (__bridge CFStringRef)name, (__bridge CFTypeRef)p, &r);
    id v = CFBridgingRelease(r);
    return err ? nil : v;
}
// Chromium and Electron only build their tree when asked. Once per process, and never
// AXEnhancedUserInterface, which upsets window managers.
static BOOL ax_activate(id app) {
    static NSMutableSet<NSNumber *> *seen;
    static dispatch_once_t one;
    dispatch_once(&one, ^{ seen = [NSMutableSet set]; });
    pid_t pid = 0;
    if (AXUIElementGetPid((__bridge AXUIElementRef)app, &pid) || pid <= 0 || yp_now() > tLimit) return NO;
    @synchronized(seen) {
        if ([seen containsObject:@(pid)]) return NO;
        [seen addObject:@(pid)];
    }
    if (AXUIElementSetAttributeValue((__bridge AXUIElementRef)app, CFSTR("AXManualAccessibility"), kCFBooleanTrue)) return NO;
    usleep(45000);
    return YES;
}
static Access gAccess = {ax_attribute, ax_param, ax_activate};

// ---- Reading values ------------------------------------------------------------------------
static BOOL unpack(id v, AXValueType type, void *o) {
    return v && CFGetTypeID((__bridge CFTypeRef)v) == AXValueGetTypeID() && AXValueGetValue((__bridge AXValueRef)v, type, o);
}
static BOOL is_finite(CGRect r) { return isfinite(r.origin.x) && isfinite(r.origin.y) && isfinite(r.size.width) && isfinite(r.size.height); }
static NSString *string_or_nil(id v) { return [v isKindOfClass:NSString.class] ? v : nil; }

static BOOL framing(id e, CGRect *o) {
    CGRect r;
    if (!unpack(gAccess.attribute(e, @"AXPosition"), kAXValueTypeCGPoint, &r.origin)) return NO;
    if (!unpack(gAccess.attribute(e, @"AXSize"), kAXValueTypeCGSize, &r.size)) return NO;
    if (!is_finite(r) || r.size.width < 10 || r.size.height < 10) return NO;
    *o = r;
    return YES;
}

// Some web fields return a flat rectangle, but in the right place: accepted if it lies inside the
// field (`field` may be NULL).
static BOOL normalize(CGRect *r, const CGRect *field) {
    if (!is_finite(*r) || (fabs(r->origin.x) <= 0.5 && fabs(r->origin.y) <= 0.5)) return NO;
    CGFloat h = r->size.height;
    if (h >= 4 && h <= 320) return YES;
    if (h < 0 || h >= 4 || !field) return NO;
    CGRect wide = CGRectInset(*field, -4, -4);
    if (r->origin.x < CGRectGetMinX(wide) || r->origin.x > CGRectGetMaxX(wide) || r->origin.y < CGRectGetMinY(wide) || r->origin.y > CGRectGetMaxY(wide)) return NO;
    r->size = CGSizeMake(2, 20);
    return YES;
}

static BOOL by_marker(id e, const CGRect *field, CGRect *o) {
    id m = gAccess.attribute(e, @"AXSelectedTextMarkerRange");
    return m && unpack(gAccess.param(e, @"AXBoundsForTextMarkerRange", m), kAXValueTypeCGRect, o) && normalize(o, field);
}

static BOOL caret(id e, const CGRect *field, CGRect *o, Source *source) {
    *source = CaretSource;
    id span = gAccess.attribute(e, @"AXSelectedTextRange");
    if (span) {
        if (unpack(gAccess.param(e, @"AXBoundsForRange", span), kAXValueTypeCGRect, o) && normalize(o, field)) return YES;
        // End of line or empty selection: the right edge of the previous character.
        CFRange p;
        if (unpack(span, kAXValueTypeCFRange, &p) && p.length == 0 && p.location > 0) {
            p = CFRangeMake(p.location - 1, 1);
            id before = CFBridgingRelease(AXValueCreate(kAXValueTypeCFRange, &p));
            if (unpack(gAccess.param(e, @"AXBoundsForRange", before), kAXValueTypeCGRect, o) && normalize(o, field)) {
                o->origin.x += o->size.width;
                o->size.width = 2;
                return YES;
            }
        }
    }
    *source = MarkerSource;
    if (by_marker(e, field, o)) return YES;
    id parent = gAccess.attribute(e, @"AXParent");
    for (int i = 0; i < 4 && parent; i++) {
        if (by_marker(parent, field, o)) return YES;
        if ([string_or_nil(gAccess.attribute(parent, @"AXRole")) isEqualToString:@"AXWebArea"]) break;
        parent = gAccess.attribute(parent, @"AXParent");
    }
    return NO;
}

// ---- Fallbacks, from most to least precise -------------------------------------------------
// `front`: frontmost app according to AppKit, when Accessibility does not provide it.
static YsFinding *find(id system, id front, CGPoint pointer) {
    YsFinding *t = [YsFinding new];
    id app = gAccess.attribute(system, @"AXFocusedApplication") ?: front;
    t.app = string_or_nil(gAccess.attribute(app, @"AXTitle"));
    id field = nil;
    CGRect c;
    BOOL known_frame = NO;
    for (int turn = 0; turn < 2; turn++) {
        if (turn && !(app && gAccess.activate(app))) break;
        field = gAccess.attribute(system, @"AXFocusedUIElement") ?: gAccess.attribute(app, @"AXFocusedUIElement");
        known_frame = field && framing(field, &c);
        if (field && caret(field, known_frame ? &c : NULL, &t->rect, &t->source)) {
            t.role = string_or_nil(gAccess.attribute(field, @"AXRole"));
            return t;
        }
    }
    if (known_frame) {
        t->rect = c;
        t->source = FieldSource;
        t.role = string_or_nil(gAccess.attribute(field, @"AXRole"));
        return t;
    }
    if (framing(gAccess.attribute(app, @"AXFocusedWindow"), &t->rect)) {
        t->source = WindowSource;
        t.role = @"AXWindow";
        return t;
    }
    t->rect = (CGRect){pointer, {2, 20}};
    t->source = PointerSource;
    return t;
}

// o = x, y (top), width, height, then 1 if there is a field to insert into. Without a field, the
// centre of the rectangle, which only serves to choose the screen.
static void destination(YsFinding *t, float *o) {
    CGRect r = t->rect;
    static NSSet *texts;
    static dispatch_once_t one;
    dispatch_once(&one, ^{ texts = [NSSet setWithObjects:@"AXTextField", @"AXTextArea", @"AXComboBox", @"AXSearchField", @"AXWebArea", nil]; });
    CGFloat x = CGRectGetMidX(r), y = CGRectGetMidY(r), half = 9;
    BOOL ok = NO;
    if (!is_finite(r)) {
        x = y = 0;
    } else if (t->source <= MarkerSource) {
        half = MIN(MAX(r.size.height / 2, 6), 16);
        ok = YES;
    } else if (t->source == FieldSource && t.role && [texts containsObject:t.role]) {
        // No caret exposed: the start of the field, one line down.
        x = r.origin.x + MIN(16, r.size.width / 2);
        y = r.origin.y + MIN(r.size.height / 2, 22);
        ok = YES;
    }
    o[0] = x; o[1] = y - half; o[2] = 2; o[3] = half * 2; o[4] = ok;
}

// Runs `search` elsewhere and waits for it at most `max` seconds; nil if it takes too long.
static YsFinding *wait_for(double max, YsFinding *(^search)(void)) {
    dispatch_semaphore_t finished = dispatch_semaphore_create(0);
    __block YsFinding *t = nil;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{
        @autoreleasepool { t = search(); }
        dispatch_semaphore_signal(finished);
    });
    return dispatch_semaphore_wait(finished, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(max * NSEC_PER_SEC))) ? nil : t;
}

// `o`: see `destination`. `app` receives the name of the target app; returns its length.
size_t ys_caret(float *o, size_t no, uint8_t *app, size_t na) {
    @autoreleasepool {
        if (no < 5) return 0;
        double start = yp_now();
        NSPoint s = NSEvent.mouseLocation;
        CGPoint pointer = CGPointMake(s.x, NSMaxY(NSScreen.screens.firstObject.frame) - s.y);
        NSRunningApplication *front = NSWorkspace.sharedWorkspace.frontmostApplication;
        pid_t pid = front.processIdentifier;
        YsFinding *t = nil;
        BOOL allowed = AXIsProcessTrusted();
        if (allowed) t = wait_for(MAX_WAITING, ^{
            tLimit = yp_now() + MAX_DURATION;
            id system = CFBridgingRelease(AXUIElementCreateSystemWide());
            // On the system-wide element, the timeout applies to the whole process.
            AXUIElementSetMessagingTimeout((__bridge AXUIElementRef)system, MESSAGE_DELAY);
            id el = pid > 0 && pid != getpid() ? CFBridgingRelease(AXUIElementCreateApplication(pid)) : nil;
            return find(system, el, pointer);
        });
        NSString *note = !allowed ? @" (no Accessibility)" : !t ? @" (app not responding)" : @"";
        if (!t) {
            t = [YsFinding new];
            t->rect = (CGRect){pointer, {2, 20}};
            t->source = PointerSource;
        }
        destination(t, o);
        NSString *name = t.app.length ? t.app : front.localizedName ?: @"";
        yp_log_c([NSString stringWithFormat:@"locating · source=%@%@ · app=%@ · (%.0f, %.0f) · %@ · %.0f ms", NAMES[t->source], note, name, o[0], o[1], o[4] ? @"insertion" : @"copy (no field)", (yp_now() - start) * 1000].UTF8String);
        NSUInteger n = 0;
        [name getBytes:app maxLength:na usedLength:&n encoding:NSUTF8StringEncoding options:0 range:NSMakeRange(0, name.length) remainingRange:NULL];
        return n;
    }
}
