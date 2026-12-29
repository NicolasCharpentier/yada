// Native system trials: the real code from native/, private pasteboards, a made-up Accessibility
// tree, a window of our own. Sends no keystroke, neither reads nor writes the user's clipboard,
// opens no settings. Run: src/system/trials/run.sh
#include "../../../native/caret.m"
#include "../../../native/insertion.m"
#include "../../../native/life.m"
#include "../../../native/menu.m"
#include "../../../native/permissions.m"
#include "../../../native/shortcut.m"
#include <time.h>

// ---- Stand-ins for the bridge --------------------------------------------------------------
double yp_now(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) * 1e-9; }
void yp_log_c(const char *m) { printf("      log: %s\n", m); }
static int gWakeups;
void yp_wake_up(void) { gWakeups++; }
static NSMutableArray *gEvts;
static dispatch_semaphore_t gReceived;
void yp_event(int32_t type, int32_t number, const char *text) {
    @synchronized(gEvts) { [gEvts addObject:@[@(type), @(number), @(text)]]; }
    dispatch_semaphore_signal(gReceived);
}

static int gFailures;
static void say(const char *what, BOOL ok) {
    if (!ok) gFailures++;
    printf("%s %s\n", ok ? "OK   " : "FAILED", what);
}

// ---- Made-up Accessibility -----------------------------------------------------------------
// An element is a dictionary of attributes; a parameterized value is stored under "name:key".
static BOOL gActivable;
static int gActivations;
static NSMutableDictionary *gAfterActivation;     // attributes that activation adds to the app
static id fake_attribute(id e, NSString *name) { return e[name]; }
static id fake_param(id e, NSString *name, id p) {
    CFRange r;
    if (unpack(p, kAXValueTypeCFRange, &r)) return e[[NSString stringWithFormat:@"%@:%ld+%ld", name, r.location, r.length]];
    return e[name];
}
static BOOL fake_activate(id app) {
    gActivations++;
    if (gActivable) [app addEntriesFromDictionary:gAfterActivation];
    return gActivable;
}
static id val(AXValueType t, const void *p) { return CFBridgingRelease(AXValueCreate(t, p)); }
static id rect(double x, double y, double l, double h) { CGRect r = CGRectMake(x, y, l, h); return val(kAXValueTypeCGRect, &r); }
static id span(long a, long n) { CFRange r = CFRangeMake(a, n); return val(kAXValueTypeCFRange, &r); }
static NSMutableDictionary *element_ax(NSString *role, double x, double y, double l, double h) {
    CGPoint p = {x, y};
    CGSize s = {l, h};
    return [@{@"AXRole" : role, @"AXPosition" : val(kAXValueTypeCGPoint, &p), @"AXSize" : val(kAXValueTypeCGSize, &s)} mutableCopy];
}
static YsFinding *search(NSMutableDictionary *field, NSMutableDictionary *app, float *o) {
    NSMutableDictionary *sys = [NSMutableDictionary dictionary];
    if (app) sys[@"AXFocusedApplication"] = app;
    if (field) sys[@"AXFocusedUIElement"] = field;
    YsFinding *t = find(sys, nil, CGPointMake(480, 360));
    destination(t, o);
    return t;
}
static BOOL matches(const float *o, float x, float y, float h, BOOL field) { return fabsf(o[0] - x) < 0.01 && fabsf(o[1] - y) < 0.01 && fabsf(o[3] - h) < 0.01 && (o[4] > 0) == field; }

static void trials_caret(void) {
    gAccess = (Access){fake_attribute, fake_param, fake_activate};
    float o[5];
    NSMutableDictionary *app = [@{@"AXTitle" : @"Notes"} mutableCopy];
    NSMutableDictionary *c = element_ax(@"AXTextArea", 200, 100, 600, 300);

    c[@"AXSelectedTextRange"] = span(5, 0);
    c[@"AXBoundsForRange:5+0"] = rect(600, 400, 2, 18);
    YsFinding *t = search(c, app, o);
    say("exact caret: centre and height", t->source == CaretSource && matches(o, 601, 400, 18, YES) && [t.app isEqual:@"Notes"] && [t.role isEqual:@"AXTextArea"]);

    c[@"AXBoundsForRange:5+0"] = rect(0, 0, 0, 0);
    c[@"AXBoundsForRange:4+1"] = rect(300, 150, 8, 20);
    t = search(c, app, o);
    say("end of line: right edge of the previous character", t->source == CaretSource && matches(o, 309, 150, 20, YES));

    c[@"AXBoundsForRange:4+1"] = nil;
    c[@"AXBoundsForRange:5+0"] = rect(350, 200, 0, 0);
    t = search(c, app, o);
    say("flat rectangle inside the field: accepted", t->source == CaretSource && matches(o, 351, 200, 20, YES));
    c[@"AXBoundsForRange:5+0"] = rect(5000, 200, 0, 0);
    say("flat rectangle outside the field: rejected", search(c, app, o)->source == FieldSource);
    say("field without a caret: start of the field", matches(o, 216, 122 - 9, 18, YES));
    c[@"AXBoundsForRange:5+0"] = rect(600, 400, 2, 100);
    search(c, app, o);
    say("very large caret: height bounded, centre kept", matches(o, 601, 450 - 16, 32, YES));
    c[@"AXBoundsForRange:5+0"] = rect(NAN, 400, 2, 18);
    say("NaN coordinate: rejected", search(c, app, o)->source == FieldSource);

    NSMutableDictionary *web = element_ax(@"AXWebArea", 0, 50, 900, 700);
    web[@"AXSelectedTextMarkerRange"] = @"marker";
    web[@"AXBoundsForTextMarkerRange"] = rect(420, 260, 1, 16);
    NSMutableDictionary *group = element_ax(@"AXGroup", 0, 50, 900, 700);
    group[@"AXParent"] = web;
    c = element_ax(@"AXTextField", 400, 250, 300, 40);
    c[@"AXParent"] = group;
    t = search(c, app, o);
    say("text marker found on an ancestor", t->source == MarkerSource && matches(o, 420.5, 260, 16, YES));
    NSMutableDictionary *outside = [web mutableCopy], *page = element_ax(@"AXWebArea", 0, 0, 900, 900);
    page[@"AXParent"] = outside;
    c[@"AXParent"] = page;
    say("the climb stops at the web page", search(c, app, o)->source == FieldSource);

    gActivable = YES;
    gActivations = 0;
    c = element_ax(@"AXTextArea", 10, 10, 200, 50);
    c[@"AXSelectedTextRange"] = span(0, 0);
    c[@"AXBoundsForRange:0+0"] = rect(40, 30, 1, 14);
    gAfterActivation = [@{@"AXFocusedUIElement" : c} mutableCopy];
    t = search(nil, [@{@"AXTitle" : @"Electron"} mutableCopy], o);
    say("Electron: tree activated then reread", gActivations == 1 && t->source == CaretSource && matches(o, 40.5, 30, 14, YES));
    gActivable = NO;

    say("focused button: not a field", !(search(element_ax(@"AXButton", 10, 10, 90, 30), app, o), o[4]));
    app[@"AXFocusedWindow"] = element_ax(@"AXWindow", 100, 100, 800, 600);
    t = search(nil, app, o);
    say("focused window: used to pick the screen, text copied", t->source == WindowSource && !o[4] && o[0] == 500);
    t = search(nil, nil, o);
    say("nothing: pointer, text copied", t->source == PointerSource && !o[4] && o[0] == 481);
    c = element_ax(@"AXTextArea", 1, 1, 50, 50);
    c[@"AXRole"] = @42;
    c[@"AXPosition"] = @"anything";
    say("values of the wrong type: no harm done", search(c, nil, o)->source == PointerSource);

    gAccess = (Access){ax_attribute, ax_param, ax_activate};
    double d = yp_now();
    YsFinding *slow = wait_for(MAX_WAITING, ^{ usleep(700000); return [YsFinding new]; });
    double elapsed = yp_now() - d;
    say([NSString stringWithFormat:@"app not responding: control returned in %.0f ms", elapsed * 1000].UTF8String, !slow && elapsed < 0.2);

    uint8_t name[256];
    d = yp_now();
    size_t n = ys_caret(o, 5, name, 256);
    elapsed = yp_now() - d;
    if (AXIsProcessTrusted()) printf("      (Accessibility granted to the terminal: fallback without permission not tried)\n");
    else say("ys_caret without Accessibility: pointer, no field", !o[4] && n <= 256 && elapsed < 0.1);
}

// ---- Clipboard -----------------------------------------------------------------------------
static void trials_paste(void) {
    NSPasteboard *b = [NSPasteboard pasteboardWithUniqueName];
    NSPasteboardItem *one = [NSPasteboardItem new], *two = [NSPasteboardItem new];
    [one setString:@"ancien é" forType:NSPasteboardTypeString];
    [one setString:@"<b>ancien</b>" forType:NSPasteboardTypeHTML];
    [one setData:[NSData dataWithBytes:"\0\1\2" length:3] forType:@"dev.yada.essai"];
    [two setData:[NSData dataWithBytes:"\x89PNG" length:4] forType:NSPasteboardTypePNG];
    write_items(b, @[one, two]);

    __block NSString *seen;
    __block NSArray *types;
    __block double sending;
    double start = yp_now();
    NSString *e = paste_into(b, @"Bonjour « é » 🎙️", ^{ sleep_until(start + 0.035); }, ^NSString *{
        sending = yp_now() - start;
        seen = [b stringForType:NSPasteboardTypeString];
        types = b.types;
        return nil;
    });
    double total = yp_now() - start;
    say("at Cmd+V, the clipboard holds the dictation", !e && [seen isEqual:@"Bonjour « é » 🎙️"]);
    say("marked transient, auto-generated and concealed", [types containsObject:@"org.nspasteboard.TransientType"] && [types containsObject:@"org.nspasteboard.AutoGeneratedType"] && [types containsObject:@"org.nspasteboard.ConcealedType"]);
    say([NSString stringWithFormat:@"Cmd+V at %.0f ms (35 requested), restored at %.0f ms", sending * 1000, total * 1000].UTF8String, sending >= 0.035 && sending < 0.06 && total - sending >= 0.2 && total - sending < 0.26);
    NSArray<NSPasteboardItem *> *r = b.pasteboardItems;
    say("restored: two items, all types, in order", r.count == 2 && [r[0].types isEqual:@[NSPasteboardTypeString, NSPasteboardTypeHTML, @"dev.yada.essai"]] && [[r[0] stringForType:NSPasteboardTypeString] isEqual:@"ancien é"] && [[r[0] dataForType:@"dev.yada.essai"] isEqual:[NSData dataWithBytes:"\0\1\2" length:3]] && [[r[1] dataForType:NSPasteboardTypePNG] length] == 4);

    e = paste_into(b, @"dictée", ^{}, ^NSString *{
        write_items(b, @[element(@"copié entre-temps", NO)]);
        return nil;
    });
    say("copy made in the meantime: kept", [[b stringForType:NSPasteboardTypeString] isEqual:@"copié entre-temps"]);
    e = paste_into(b, @"dictée", ^{}, ^NSString *{ return @"reason"; });
    say("Cmd+V failure: error returned, clipboard restored", [e isEqual:@"reason"] && [[b stringForType:NSPasteboardTypeString] isEqual:@"copié entre-temps"]);
    [b clearContents];
    paste_into(b, @"dictée", ^{}, ^NSString *{ return nil; });
    say("clipboard empty at the start: empty at the end", b.pasteboardItems.count == 0);
    say("ordinary copy: no marker", element(@"x", NO).types.count == 1);

    NSPasteboardItem *large = [NSPasteboardItem new];
    [large setData:[NSMutableData dataWithLength:40 << 20] forType:NSPasteboardTypeTIFF];
    write_items(b, @[large]);
    start = yp_now();
    paste_into(b, @"dictée", ^{ sending = yp_now() - start; }, ^NSString *{ return nil; });
    say([NSString stringWithFormat:@"40 MB image: dictation ready in %.0f ms, image restored", sending * 1000].UTF8String, [b dataForType:NSPasteboardTypeTIFF].length == 40 << 20);
    [b releaseGlobally];

    // The real entry point, only where it cannot paste anything.
    ys_paste((const uint8_t *)"", 0, 15);
    dispatch_semaphore_wait(gReceived, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC));
    say("empty text: success without touching anything", [gEvts.lastObject isEqual:@[@(YP_PASTE), @1, @""]]);
    if (!AXIsProcessTrusted()) {
        NSInteger before = NSPasteboard.generalPasteboard.changeCount;
        [gEvts removeAllObjects];
        ys_paste((const uint8_t *)"rien", 4, 15);
        dispatch_semaphore_wait(gReceived, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC));
        say("without Accessibility: readable error, clipboard untouched", [gEvts[0][1] intValue] == 0 && [gEvts[0][2] containsString:@"Accessibility"] && NSPasteboard.generalPasteboard.changeCount == before);
        dispatch_semaphore_wait(gReceived, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC));
        say("… then the permissions screen is requested", [gEvts.lastObject isEqual:@[@(YP_MENU), @0, @"permissions"]]);
    }
}

// A window of our own, one point in size, almost invisible, which does not take the keyboard.
static void trials_panel(void) {
    NSPanel *w = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 1, 1) styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel backing:NSBackingStoreBuffered defer:NO];
    w.releasedWhenClosed = NO;
    w.alphaValue = 0.02;
    w.animationBehavior = NSWindowAnimationBehaviorNone;     // like Blood's panel
    ys_new_dictation();
    say("dictation without keyboard: no panel to wait for", !gPanel);
    [w orderFrontRegardless];
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
    // The announcement macOS makes when a window takes the keyboard.
    [NSNotificationCenter.defaultCenter postNotificationName:NSWindowDidBecomeKeyNotification object:w];
    say("panel that took the keyboard: remembered", gPanel == w);
    CGWindowID n = (CGWindowID)w.windowNumber;
    if (!on_screen(n)) {
        gFailures++;
        printf("FAILED the trial window is not on screen\n");
    }
    double d = yp_now();
    say("panel never withdrawn: the wait ends", !await_withdrawal(n, 0.1) && yp_now() - d < 0.15);
    dispatch_semaphore_t s = dispatch_semaphore_create(0);
    __block BOOL left = NO;
    __block double seen = 0;
    dispatch_async(dispatch_get_global_queue(0, 0), ^{
        left = await_withdrawal(n, 0.6);
        seen = yp_now();
        dispatch_semaphore_signal(s);
    });
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.08]];
    double withdrawn = yp_now();
    [w orderOut:nil];
    // As in the app, the loop keeps running.
    while (!seen) [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.002]];
    dispatch_semaphore_wait(s, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC));
    say([NSString stringWithFormat:@"panel withdrawal seen in %.0f ms, never before", (seen - withdrawn) * 1000].UTF8String, left && seen >= withdrawn && seen - withdrawn < 0.1);
    ys_new_dictation();
    say("next dictation: forgotten", !gPanel);
}

// ---- Icon and menu, off screen -------------------------------------------------------------
static void png(NSString *file_path, NSSize t, CGFloat scale, void (^drawing)(void)) {
    NSBitmapImageRep *b = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:t.width * scale pixelsHigh:t.height * scale bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    b.size = t;
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:b];
    drawing();
    [NSGraphicsContext restoreGraphicsState];
    [[b representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:file_path atomically:YES];
}
// Tints a template image the way the menu bar does; leaves color icons as drawn.
static NSImage *apply_tint(NSImage *im, NSColor *c) {
    if (!im.template) return im;
    return [NSImage imageWithSize:im.size flipped:NO drawingHandler:^BOOL(NSRect r) {
        [im drawInRect:r];
        [c set];
        NSRectFillUsingOperation(r, NSCompositingOperationSourceIn);
        return YES;
    }];
}
static void draw_menu(NSMenu *m, CGFloat x, CGFloat top, CGFloat l, BOOL night) {
    CGFloat y = top - 5;
    NSColor *ink = night ? NSColor.whiteColor : NSColor.blackColor;
    for (NSMenuItem *i in m.itemArray) {
        if (i.separatorItem) {
            [[ink colorWithAlphaComponent:0.15] set];
            NSRectFillUsingOperation(NSMakeRect(x + 12, y - 6, l - 24, 1), NSCompositingOperationSourceOver);
            y -= 11;
            continue;
        }
        NSDictionary *a = @{NSFontAttributeName : [NSFont menuFontOfSize:13], NSForegroundColorAttributeName : [ink colorWithAlphaComponent:i.enabled ? 0.9 : 0.35]};
        [i.title drawAtPoint:NSMakePoint(x + 22, y - 19) withAttributes:a];
        if (i.state) [@"✓" drawAtPoint:NSMakePoint(x + 8, y - 19) withAttributes:a];
        if (i.submenu) [@"›" drawAtPoint:NSMakePoint(x + l - 18, y - 19) withAttributes:a];
        y -= 22;
    }
}
static CGFloat height(NSMenu *m) {
    CGFloat h = 10;
    for (NSMenuItem *i in m.itemArray) h += i.separatorItem ? 11 : 22;
    return h;
}
static void images(NSString *folder) {
    NSArray *themes = @[@"gallium", @"reflet"];
    NSArray *states = @[@"idle", @"listening", @"processing"];
    png([folder stringByAppendingPathComponent:@"icones.png"], NSMakeSize(420, 400), 2, ^{
        for (int t = 0; t < 2; t++) {
            CGFloat baseY = (1 - t) * 200;
            for (int night = 0; night < 2; night++) {
                [[NSColor colorWithWhite:night ? 0.13 : 0.93 alpha:1] set];
                NSRectFill(NSMakeRect(0, baseY + (night ? 0 : 100), 420, 100));
                for (int e = 0; e < 3; e++) {
                    NSImage *im = apply_tint(icon(themes[t], states[e]), night ? NSColor.whiteColor : NSColor.blackColor);
                    [im drawInRect:NSMakeRect(20 + e * 135, baseY + (night ? 0 : 100) + 15, 88, 72)];     // enlarged 4 times
                    [im drawInRect:NSMakeRect(20 + e * 135 + 96, baseY + (night ? 0 : 100) + 41, 22, 18)]; // actual size
                }
            }
        }
    });
    NSString *spec = [@[@"theme\t@\tgallium", @"icon\t@\tidle", @"toggle\t\tDémarrer la dictée (Cmd+Shift+D)", @"-", @"info\tg\tDernières dictées",
        @"recent:0\t\t14:32 · On se retrouve demain à dix heures…", @"recent:1\t\t11:05 · Bonjour.", @"-", @"themes\t>\tThème",
        @"theme:gallium\t\tGallium", @"theme:cobalt\tc\tCobalt", @"theme:onyx\t\tOnyx", @"end\t<\t", @"-", @"info\tg\tModèles : prêts", @"info\tg\tMicro : autorisé",
        @"accessibility\t\tAccessibilité : requise (cliquer pour autoriser)", @"-", @"permissions\t\tVérifier les permissions", @"-", @"quit\t\tQuitter Yada"] componentsJoinedByString:@"\n"];
    NSString *theme = @"gallium", *state = @"idle", *bubble = @"Yada";
    NSMenu *m = build(spec, &theme, &state, &bubble);
    NSMenu *sub = [m itemWithTitle:@"Thème"].submenu;
    say("menu: 15 lines, submenu of 3 themes with one checked, status lines greyed out", m.itemArray.count == 15 && sub.itemArray.count == 3 && sub.itemArray[1].state && !m.itemArray[2].enabled && m.itemArray[3].enabled && [theme isEqual:@"gallium"] && [state isEqual:@"idle"]);
    CGFloat h = height(m) + 40;
    png([folder stringByAppendingPathComponent:@"menu.png"], NSMakeSize(1000, h), 2, ^{
        for (int night = 0; night < 2; night++) {
            CGFloat x = night * 500;
            [[NSColor colorWithWhite:night ? 0.1 : 0.85 alpha:1] set];
            NSRectFill(NSMakeRect(x, 0, 500, h));
            [apply_tint(icon(theme, state), night ? NSColor.whiteColor : NSColor.blackColor) drawInRect:NSMakeRect(x + 16, h - 21, 22, 18)];
            [[NSColor colorWithWhite:night ? 0.2 : 0.97 alpha:1] set];
            [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(x + 10, h - 26 - height(m), 360, height(m)) xRadius:9 yRadius:9] fill];
            [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(x + 373, h - 170 - height(sub), 118, height(sub)) xRadius:9 yRadius:9] fill];
            draw_menu(m, x + 10, h - 26, 360, night);
            draw_menu(sub, x + 373, h - 170, 118, night);
        }
    });
    BOOL ok = YES;
    for (NSString *e in states) {
        NSImage *g = icon(@"gallium", e), *r = icon(@"reflet", e);
        ok &= g.template && !r.template && g.accessibilityDescription.length && r.accessibilityDescription.length;
    }
    say("icons: gallium template, reflet color, all described for VoiceOver", ok);
}

static void trials_permissions(void) {
    for (uint32_t i = 0; i < 2; i++) say(i ? "Accessibility pane: address recognized by Settings" : "Microphone pane: address recognized by Settings", [[NSWorkspace.sharedWorkspace URLForApplicationToOpenURL:settings_panel(i)].path containsString:@"System Settings"]);
    uint8_t o[1024];
    NSString *d = [[NSString alloc] initWithBytes:o length:ys_data(o, 1024) encoding:NSUTF8StringEncoding];
    say("data folder: yada", [d hasSuffix:@"/Library/Application Support/yada"]);
    // macOS's announcement, replayed in our process only.
    follow_accessibility(NSNotificationCenter.defaultCenter);
    [NSNotificationCenter.defaultCenter postNotificationName:@"com.apple.accessibility.api" object:nil];
    for (int i = 0; i < 30 && !gWakeups; i++) [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
    say("Accessibility change: the loop is woken", gWakeups > 0);
}

// ---- Shortcut ------------------------------------------------------------------------------
static NSString *label(NSString *c) {
    uint8_t o[128];
    size_t n = yp_shortcut_label((const uint8_t *)c.UTF8String, strlen(c.UTF8String), o, sizeof o);
    return to_string(o, n);
}
static int32_t lay(const char *c) { return yp_shortcut((const uint8_t *)c, strlen(c)); }
// Posts a key event to our own queue and reads the queue like Blood does. True if it came through.
static BOOL key_event(NSEventType type, UInt16 code, NSEventModifierFlags f, BOOL repeat) {
    BOOL flags = type == NSEventTypeFlagsChanged;
    NSEvent *e = [NSEvent keyEventWithType:type location:NSZeroPoint modifierFlags:f timestamp:0 windowNumber:0 context:nil characters:flags ? @"" : @"x" charactersIgnoringModifiers:flags ? @"" : @"x" isARepeat:repeat keyCode:code];
    [NSApp postEvent:e atStart:NO];
    return [NSApp nextEventMatchingMask:NSEventMaskKeyDown | NSEventMaskKeyUp | NSEventMaskFlagsChanged untilDate:[NSDate dateWithTimeIntervalSinceNow:0.2] inMode:NSDefaultRunLoopMode dequeue:YES] != nil;
}
static NSString *captured(void) {
    NSMutableArray *o = [NSMutableArray array];
    @synchronized(gEvts) {
        for (NSArray *e in gEvts) if ([e[0] intValue] == YP_CAPTURE) [o addObject:[NSString stringWithFormat:@"%@%@", [e[1] intValue] ? @"=" : @"", e[2]]];
        [gEvts removeAllObjects];
    }
    return [o componentsJoinedByString:@" "];
}
static void trials_shortcut(void) {
    say("label: modifiers in the order of the menus", [label(@"cmd+shift+alt+ctrl+k49") isEqualToString:@"⌃⌥⇧⌘Space"]);
    say("label: modifiers alone, function key, nonsense", [label(@"ctrl+alt") isEqualToString:@"⌃⌥"] && [label(@"k80") isEqualToString:@"F19"] && !label(@"cmd+nope").length && !label(@"k999").length);
    // Whatever the layout of this Mac: the key found for a letter is the one marked with it.
    BOOL found = YES;
    for (NSString *c in @[@"a", @"d", @"m", @"q", @"z"]) found &= [label([@"cmd+" stringByAppendingString:c]) isEqualToString:[@"⌘" stringByAppendingString:c.uppercaseString]] && [typed_by(code_of(c)) isEqualToString:c.uppercaseString];
    say("a letter is the key marked with it in the current layout", found);
    say("a combination nobody uses is set", lay("ctrl+alt+shift+k80") == 0 && gRef);
    say("an unreadable one leaves the previous one", lay("ctrl+nope") == 1 && lay("ctrl+alt") == 1 && gRef);

    [gEvts removeAllObjects];
    NSEventModifierFlags cmd = NSEventModifierFlagCommand, alt = NSEventModifierFlagOption;
    say("without a capture, keys pass", key_event(NSEventTypeKeyDown, 2, alt, NO) && !captured().length);
    yp_capture(1);
    say("capture: the shortcut is withdrawn", !gRef);
    key_event(NSEventTypeKeyUp, 36, 0, NO);
    key_event(NSEventTypeFlagsChanged, 58, alt, NO);
    BOOL passed = key_event(NSEventTypeKeyDown, 2, alt, NO) | key_event(NSEventTypeKeyDown, 2, alt, YES) | key_event(NSEventTypeKeyUp, 2, alt, NO);
    NSString *c = captured();
    say("held, then released: one choice, repeats and the release of Enter ignored", !passed && [c isEqualToString:@"alt alt+k2 =alt+k2"]);
    key_event(NSEventTypeKeyDown, 12, cmd, NO);
    key_event(NSEventTypeFlagsChanged, 55, 0, NO);
    c = captured();
    say("Cmd released first, without the key's own release", [c isEqualToString:@"cmd+k12 =cmd+k12 "]);
    key_event(NSEventTypeKeyDown, 53, 0, NO);
    key_event(NSEventTypeKeyUp, 53, 0, NO);
    say("Escape comes back too", [captured() isEqualToString:@"k53 =k53 "]);
    yp_capture(0);
    say("afterwards, keys pass again", key_event(NSEventTypeKeyDown, 2, 0, NO) && !captured().length);
    withdraw();
}

// ---- Uninstalling --------------------------------------------------------------------------
// In a made-up home, for an identifier nobody has: what is Yada's goes, its neighbours stay.
static void trials_uninstall(void) {
    NSFileManager *f = NSFileManager.defaultManager;
    NSString *home = [NSTemporaryDirectory() stringByAppendingPathComponent:[@"yada home " stringByAppendingString:NSUUID.UUID.UUIDString]];
    NSString *caches = [home stringByAppendingPathComponent:@"shaders"], *ident = @"dev.yada.nobody";
    NSString *app = [home stringByAppendingPathComponent:@"Applications/Yada's copy.app"];
    NSArray *neighbours = @[@"Library/Application Support/yada-other/a", @"Library/Logs/other.log", @"Library/Caches/yada/modeles/a", @"Library/Caches/dev.yada.nobody2/a", @"Applications/Other.app/a", @"shaders/other/a"];
    NSMutableArray *files = [NSMutableArray arrayWithObject:[app stringByAppendingPathComponent:@"Contents/a"]];
    for (NSString *p in belongings(home, caches, ident)) [files addObject:p.pathExtension.length && ![p.lastPathComponent isEqualToString:ident] ? p : [p stringByAppendingPathComponent:@"sub/a"]];
    NSUInteger ours = files.count;
    for (NSString *p in neighbours) [files addObject:[home stringByAppendingPathComponent:p]];
    for (NSString *p in files) {
        [f createDirectoryAtPath:p.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
        [@"x" writeToFile:p atomically:NO encoding:NSUTF8StringEncoding error:nil];
    }
    BOOL refused = !erase(0, home, caches, @"", app) && !erase(0, home, caches, @"com.apple.finder", app) && !erase(0, @"", caches, ident, app) && !erase(0, @"/", caches, ident, app) && !erase(0, home, caches, ident, app.stringByDeletingLastPathComponent) && !ys_uninstall();
    say("uninstall: refused without a home, an identifier of ours and an app", refused);
    NSTask *alive = [NSTask launchedTaskWithLaunchPath:@"/bin/sleep" arguments:@[@"1"]];
    BOOL started = erase(alive.processIdentifier, home, caches, ident, app);
    usleep(400000);
    BOOL waits = [f fileExistsAtPath:files[0]] && [f fileExistsAtPath:files[1]];
    [alive waitUntilExit];
    for (int i = 0; i < 80 && [f fileExistsAtPath:app]; i++) usleep(100000);
    say("uninstall: waits for Yada to quit", started && waits);
    BOOL gone = ![f fileExistsAtPath:app], stay = YES;
    for (NSUInteger i = 0; i < files.count; i++) if (i < ours) gone &= ![f fileExistsAtPath:files[i]]; else stay &= [f fileExistsAtPath:files[i]];
    say("uninstall: everything of ours is gone, the app included", gone);
    say("uninstall: the neighbours stay", stay);
    [f removeItemAtPath:home error:nil];
}

int main(int argc, char **argv) {
    @autoreleasepool {
        gEvts = [NSMutableArray array];
        gReceived = dispatch_semaphore_create(0);
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        trials_caret();
        trials_paste();
        trials_panel();
        trials_permissions();
        trials_shortcut();
        trials_uninstall();
        images(argc > 1 ? @(argv[1]) : @".");
        printf("%d failure(s)\n", gFailures);
        return gFailures != 0;
    }
}
