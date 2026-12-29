// Menu bar icon and menu.
#import <AppKit/AppKit.h>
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
// A drop of blood marked with a Y: outlined when idle, solid between two waves while listening,
// outlined with three dots while processing. A template image, so macOS tints it in light mode,
// in dark mode and when selected. Same width in every state.
static const NSSize SIZE = {22, 18};

static NSBezierPath *droplet(CGFloat withdrawal) {
    CGFloat r = 5.9 - withdrawal, x = 11, y = 6.9, top = 17.4 - withdrawal * 1.9;
    NSBezierPath *p = [NSBezierPath bezierPath];
    [p moveToPoint:NSMakePoint(x, top)];
    [p curveToPoint:NSMakePoint(x + r, y) controlPoint1:NSMakePoint(x + r * 0.28, top - 3.1) controlPoint2:NSMakePoint(x + r, y + 3.3)];
    [p appendBezierPathWithArcWithCenter:NSMakePoint(x, y) radius:r startAngle:0 endAngle:180 clockwise:YES];
    [p curveToPoint:NSMakePoint(x, top) controlPoint1:NSMakePoint(x - r, y + 3.3) controlPoint2:NSMakePoint(x - r * 0.28, top - 3.1)];
    [p closePath];
    p.lineJoinStyle = NSLineJoinStyleRound;
    return p;
}
static NSBezierPath *letter(void) {
    NSBezierPath *p = [NSBezierPath bezierPath];
    [p moveToPoint:NSMakePoint(8.8, 9.6)];
    [p lineToPoint:NSMakePoint(11, 6.7)];
    [p lineToPoint:NSMakePoint(13.2, 9.6)];
    [p moveToPoint:NSMakePoint(11, 6.7)];
    [p lineToPoint:NSMakePoint(11, 3.7)];
    p.lineCapStyle = NSLineCapStyleRound;
    p.lineJoinStyle = NSLineJoinStyleRound;
    return p;
}
static NSImage *icon(NSString *state) {
    BOOL listening = [state isEqualToString:@"listening"], processing = [state isEqualToString:@"processing"];
    NSImage *im = [NSImage imageWithSize:SIZE flipped:NO drawingHandler:^BOOL(NSRect r) {
        [NSColor.blackColor set];
        if (listening) {
            [droplet(0) fill];
            for (int c = -1; c <= 1; c += 2) {
                NSBezierPath *wave = [NSBezierPath bezierPath];
                [wave appendBezierPathWithArcWithCenter:NSMakePoint(11, 6.9) radius:9 startAngle:c > 0 ? -32 : 148 endAngle:c > 0 ? 32 : 212];
                wave.lineWidth = 1.5;
                wave.lineCapStyle = NSLineCapStyleRound;
                [wave stroke];
            }
            NSGraphicsContext.currentContext.compositingOperation = NSCompositingOperationDestinationOut;
        } else {
            NSBezierPath *g = droplet(0.7);
            g.lineWidth = 1.4;
            [g stroke];
        }
        if (processing) {
            for (int i = -1; i <= 1; i++) [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(11 + i * 2.9 - 0.95, 5.85, 1.9, 1.9)] fill];
        } else {
            NSBezierPath *y = letter();
            y.lineWidth = listening ? 1.6 : 1.4;
            [y stroke];
        }
        return YES;
    }];
    im.template = YES;
    im.accessibilityDescription = listening ? @"Yada, listening" : processing ? @"Yada, working" : @"Yada";
    return im;
}

// ---- Menu ----------------------------------------------------------------------------------
static NSMenu *new_one(void) {
    NSMenu *m = [NSMenu new];
    m.autoenablesItems = NO;
    return m;
}
// See `compose_menu` for the format. `*state` and `*bubble`: icon and tooltip, if given.
static NSMenu *build(NSString *spec, NSString **state, NSString **bubble) {
    NSMutableArray<NSMenu *> *stack = [NSMutableArray arrayWithObject:new_one()];
    for (NSString *l in [spec componentsSeparatedByString:@"\n"]) {
        if ([l isEqualToString:@"-"]) { [stack.lastObject addItem:NSMenuItem.separatorItem]; continue; }
        NSArray<NSString *> *c = [l componentsSeparatedByString:@"\t"];
        if (c.count < 3) continue;
        if ([c[1] isEqualToString:@"@"]) { if ([c[0] isEqualToString:@"tooltip"]) *bubble = c[2]; else *state = c[2]; continue; }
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
        NSString *state = @"idle", *bubble = @"Yada";
        gItem.menu = build(spec, &state, &bubble);
        gItem.button.toolTip = bubble;
        if (![state isEqualToString:gIcon]) {
            gIcon = state;
            gItem.button.image = icon(state);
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
