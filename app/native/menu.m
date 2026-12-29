// Menu bar icon and menu.
#import <AppKit/AppKit.h>
#include <math.h>
#include "bridge.h"

@interface YsTarget : NSObject
@end
@implementation YsTarget
- (void)click:(NSMenuItem *)i { yp_event(YP_MENU, 0, [i.representedObject UTF8String]); }
@end

static NSStatusItem *gItem;
static YsTarget *gTarget;
static NSString *gLast, *gIcon;

// ---- Icon ----------------------------------------------------------------------------------
// Follows the active theme. Same width in every state.
// - Gallium: the organic liquid-metal drop shape (template image): muted grey when idle, bright
//   full-contrast and slightly fuller while listening, pierced by three dots while processing.
// - Reflet: the recording light (matching reflet.metal): domed grey disc when idle, glowing red
//   disc with a soft halo while listening, domed grey disc with three dots while processing.
static const NSSize SIZE = {22, 18};

static NSColor *hex_color(uint32_t c, CGFloat a) {
    return [NSColor colorWithSRGBRed:((c >> 16) & 255) / 255.0
                               green:((c >> 8) & 255) / 255.0
                                blue:(c & 255) / 255.0
                               alpha:a];
}

// Closed smooth contour matching Gallium's liquid deformation (`gallium.metal` at t = 0.72).
static NSBezierPath *gallium_blob(CGFloat rx, CGFloat ry) {
    const int N = 48;
    const double t = 0.72;
    NSBezierPath *p = [NSBezierPath bezierPath];
    for (int i = 0; i < N; i++) {
        double a = (double)i * (2.0 * M_PI / N);
        double ux = cos(a), uy = sin(a);
        // AppKit is y-up; negate uy so the silhouette matches the Metal shader's y-down orientation.
        double sy = -uy;
        double billow = sin(4.3 * ux + 1.6 * sy + t * 4.0) + 0.54 * cos(5.1 * sy - 3.1 * ux - t * 5.0);
        double scale = 1.0 / (1.0 + 0.068 * billow);
        NSPoint pt = NSMakePoint(11.0 + rx * scale * ux, 9.0 + ry * scale * uy);
        if (i == 0) [p moveToPoint:pt];
        else [p lineToPoint:pt];
    }
    [p closePath];
    return p;
}

static void draw_three_dots(CGFloat spacing, CGFloat radius) {
    NSGraphicsContext.currentContext.compositingOperation = NSCompositingOperationDestinationOut;
    [NSColor.blackColor set];
    for (int i = -1; i <= 1; i++) {
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(11.0 + i * spacing - radius, 9.0 - radius, radius * 2.0, radius * 2.0)] fill];
    }
    NSGraphicsContext.currentContext.compositingOperation = NSCompositingOperationSourceOver;
}

static NSImage *gallium_icon(BOOL listening, BOOL processing) {
    NSImage *im = [NSImage imageWithSize:SIZE flipped:NO drawingHandler:^BOOL(NSRect r) {
        (void)r;
        CGFloat rx = listening ? 6.6 : 6.0;
        CGFloat ry = listening ? 6.0 : 5.4;
        CGFloat alpha = listening ? 1.0 : (processing ? 0.65 : 0.46);
        [[NSColor colorWithWhite:0.0 alpha:alpha] set];
        [gallium_blob(rx, ry) fill];
        if (processing) draw_three_dots(2.9, 0.92);
        return YES;
    }];
    im.template = YES;
    return im;
}

static NSImage *reflet_icon(BOOL listening, BOOL processing) {
    NSImage *im = [NSImage imageWithSize:SIZE flipped:NO drawingHandler:^BOOL(NSRect r) {
        (void)r;
        NSPoint center = NSMakePoint(11.0, 9.0);
        if (listening) {
            // Soft red halo, then the domed red recording disc (colors from reflet.metal).
            CGFloat halo_r = 8.8;
            NSGradient *halo = [[NSGradient alloc] initWithColorsAndLocations:
                hex_color(0xFF3828, 0.52), 0.0,
                hex_color(0xFF3828, 0.20), 0.52,
                hex_color(0xFF3828, 0.0), 1.0, nil];
            [halo drawFromCenter:center radius:2.0 toCenter:center radius:halo_r options:0];

            CGFloat disc_r = 5.1;
            NSBezierPath *disc = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(center.x - disc_r, center.y - disc_r, disc_r * 2.0, disc_r * 2.0)];
            NSGradient *g = [[NSGradient alloc] initWithColorsAndLocations:
                hex_color(0xFF6A58, 1.0), 0.0,
                hex_color(0xF93526, 1.0), 0.55,
                hex_color(0xDB1F14, 1.0), 1.0, nil];
            [NSGraphicsContext saveGraphicsState];
            [disc addClip];
            [g drawFromCenter:NSMakePoint(center.x - disc_r * 0.25, center.y + disc_r * 0.35) radius:0.0 toCenter:center radius:disc_r * 1.15 options:NSGradientDrawsAfterEndingLocation];
            [NSGraphicsContext restoreGraphicsState];
        } else {
            // Unlit grey domed disc (colors from reflet.metal).
            CGFloat disc_r = 4.9;
            NSBezierPath *disc = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(center.x - disc_r, center.y - disc_r, disc_r * 2.0, disc_r * 2.0)];
            NSGradient *g = [[NSGradient alloc] initWithColorsAndLocations:
                hex_color(0xA9ACB2, 1.0), 0.0,
                hex_color(0x85888F, 1.0), 0.55,
                hex_color(0x63666D, 1.0), 1.0, nil];
            [NSGraphicsContext saveGraphicsState];
            [disc addClip];
            [g drawFromCenter:NSMakePoint(center.x - disc_r * 0.25, center.y + disc_r * 0.35) radius:0.0 toCenter:center radius:disc_r * 1.15 options:NSGradientDrawsAfterEndingLocation];
            [NSGraphicsContext restoreGraphicsState];
            if (processing) draw_three_dots(2.7, 0.85);
        }
        return YES;
    }];
    im.template = NO;
    return im;
}

static NSImage *icon(NSString *theme, NSString *state) {
    BOOL listening = [state isEqualToString:@"listening"], processing = [state isEqualToString:@"processing"];
    NSImage *im = [theme isEqualToString:@"reflet"] ? reflet_icon(listening, processing) : gallium_icon(listening, processing);
    im.accessibilityDescription = listening ? @"Yada, listening" : processing ? @"Yada, working" : @"Yada";
    return im;
}

// ---- Menu ----------------------------------------------------------------------------------
static NSMenu *new_one(void) {
    NSMenu *m = [NSMenu new];
    m.autoenablesItems = NO;
    return m;
}
// See `compose_menu` for the format. `*theme`, `*state` and `*bubble`: icon and tooltip, if given.
static NSMenu *build(NSString *spec, NSString **theme, NSString **state, NSString **bubble) {
    NSMutableArray<NSMenu *> *stack = [NSMutableArray arrayWithObject:new_one()];
    for (NSString *l in [spec componentsSeparatedByString:@"\n"]) {
        if ([l isEqualToString:@"-"]) { [stack.lastObject addItem:NSMenuItem.separatorItem]; continue; }
        NSArray<NSString *> *c = [l componentsSeparatedByString:@"\t"];
        if (c.count < 3) continue;
        if ([c[1] isEqualToString:@"@"]) {
            if ([c[0] isEqualToString:@"tooltip"]) *bubble = c[2];
            else if ([c[0] isEqualToString:@"theme"]) *theme = c[2];
            else *state = c[2];
            continue;
        }
        if ([c[1] containsString:@"<"]) { if (stack.count > 1) [stack removeLastObject]; continue; }
        NSMenuItem *i = [[NSMenuItem alloc] initWithTitle:c[2] action:@selector(click:) keyEquivalent:@""];
        i.target = gTarget;
        i.representedObject = c[0];
        i.enabled = ![c[1] containsString:@"g"];
        i.state = [c[1] containsString:@"c"] ? NSControlStateValueOn : NSControlStateValueOff;
        [stack.lastObject addItem:i];
        if ([c[1] containsString:@">"]) {
            i.submenu = new_one();
            [stack addObject:i.submenu];
        }
    }
    return stack.firstObject;
}

// Sets the icon and the menu; does nothing if `spec` has not changed. A click comes back as YP_MENU.
void ys_menu(const uint8_t *p, size_t n) {
    @autoreleasepool {
        NSString *spec = [[NSString alloc] initWithBytes:p length:n encoding:NSUTF8StringEncoding];
        if (!spec || [spec isEqualToString:gLast]) return;
        gLast = spec;
        if (!gItem) {
            gTarget = [YsTarget new];
            gItem = [NSStatusBar.systemStatusBar statusItemWithLength:NSSquareStatusItemLength];
        }
        NSString *theme = @"gallium", *state = @"idle", *bubble = @"Yada";
        gItem.menu = build(spec, &theme, &state, &bubble);
        gItem.button.toolTip = bubble;
        NSString *key = [NSString stringWithFormat:@"%@:%@", theme, state];
        if (![key isEqualToString:gIcon]) {
            gIcon = key;
            gItem.button.image = icon(theme, state);
        }
    }
}
uint32_t ys_menu_visible(void) { return gItem.button.window != nil; }

static BOOL click_on(NSMenu *m, NSString *id) {
    for (NSMenuItem *i in m.itemArray) {
        if ([i.representedObject isEqual:id] && !i.submenu && i.enabled) { [gTarget click:i]; return YES; }
        if (i.submenu && click_on(i.submenu, id)) return YES;
    }
    return NO;
}
// Proof and tests: the same path as a real click.
uint32_t ys_menu_click(const uint8_t *p, size_t n) {
    @autoreleasepool { return click_on(gItem.menu, [[NSString alloc] initWithBytes:p length:n encoding:NSUTF8StringEncoding]); }
}
