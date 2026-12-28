// Trials that show nothing: the real app, but none of its windows can reach the screen, take the
// keyboard, activate the app or enter the Dock. Call before anything else.
#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#include "bridge.h"

static BOOL gWithout;
static void replace_with(Class c, SEL s, id block) {
    Method m = class_getInstanceMethod(c, s);
    if (m) class_replaceMethod(c, s, imp_implementationWithBlock(block), method_getTypeEncoding(m));
}
void ys_headless(void) {
    gWithout = YES;
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        replace_with(NSApplication.class, @selector(setActivationPolicy:), ^BOOL(id s, NSApplicationActivationPolicy p) { return YES; });
        replace_with(NSApplication.class, @selector(activateIgnoringOtherApps:), ^(id s, BOOL f) {});
        replace_with(NSApplication.class, @selector(activate), ^(id s) {});
        for (NSString *n in @[@"orderFront:", @"makeKeyAndOrderFront:", @"orderBack:"]) replace_with(NSWindow.class, NSSelectorFromString(n), ^(id s, id x) {});
        for (NSString *n in @[@"orderFrontRegardless", @"makeKeyWindow", @"makeMainWindow"]) replace_with(NSWindow.class, NSSelectorFromString(n), ^(id s) {});
        replace_with(NSWindow.class, @selector(orderWindow:relativeTo:), ^(id s, NSWindowOrderingMode m, NSInteger w) {});
    }
}
uint32_t ys_is_headless(void) { return gWithout; }
// Proof: windows of this process actually on screen, according to the window server.
uint32_t ys_windows_on_screen(void) {
    NSArray *l = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, kCGNullWindowID));
    uint32_t n = 0;
    for (NSDictionary *d in l) n += [d[(id)kCGWindowOwnerPID] intValue] == getpid();
    return n;
}
