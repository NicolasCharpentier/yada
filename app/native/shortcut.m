// Global shortcut: setting it, naming it, and reading one typed by the user.
//
// A combination is written "cmd+shift+k2": modifiers, then the key by its macOS code, so that it stays
// the same physical key on every keyboard layout. On the command line, a letter works too ("cmd+d"):
// it is looked up in the current layout, so "a" is the key marked A on AZERTY as on QWERTY.
#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>
#import <objc/runtime.h>
#include "bridge.h"

static NSString *to_string(const uint8_t *p, size_t n) { return [[NSString alloc] initWithBytes:p length:n encoding:NSUTF8StringEncoding] ?: @""; }

// ---- Keys and layouts --------------------------------------------------------------------
// What a key types without modifiers, in upper case; "" if nothing readable.
static NSString *typed_by(UInt32 code) {
    TISInputSourceRef s = TISCopyCurrentKeyboardLayoutInputSource();
    CFDataRef d = s ? TISGetInputSourceProperty(s, kTISPropertyUnicodeKeyLayoutData) : NULL;
    UniChar o[8];
    UniCharCount n = 0;
    UInt32 dead = 0;
    if (d) UCKeyTranslate((const UCKeyboardLayout *)CFDataGetBytePtr(d), (UInt16)code, kUCKeyActionDisplay, 0, LMGetKbdType(), kUCKeyTranslateNoDeadKeysMask, &dead, 8, &n, o);
    if (s) CFRelease(s);
    NSString *t = [[NSString stringWithCharacters:o length:n] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!t.length || [t rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].length) return @"";
    return [t isEqualToString:@"ß"] ? t : t.uppercaseString;
}
static UInt32 code_of(NSString *key) {
    if ([key isEqualToString:@"space"] || [key isEqualToString:@"espace"]) return kVK_Space;
    if (key.length > 1 && [key hasPrefix:@"k"]) {
        int code = 0;
        NSScanner *s = [NSScanner scannerWithString:[key substringFromIndex:1]];
        return [s scanInt:&code] && s.atEnd && code >= 0 && code < 128 ? (UInt32)code : UINT32_MAX;
    }
    if (key.length != 1) return UINT32_MAX;
    for (UInt32 i = 0; i < 51; i++) if ([typed_by(i) isEqualToString:key.uppercaseString]) return i;
    // A layout without Latin letters: the place of the key on an American keyboard.
    static const char *ansi = "asdfhgzxcv\0bqweryt123465=97-80]ou[ip\0lj'k;\\,/nm.";
    for (UInt32 i = 0; i < 48; i++) if (ansi[i] && ansi[i] == [key characterAtIndex:0]) return i;
    return UINT32_MAX;
}
static NSString *name_of(UInt32 code) {
    static NSDictionary<NSNumber *, NSString *> *names;
    if (!names) names = @{@(kVK_Space) : @"Space", @(kVK_Return) : @"↩", @(kVK_Tab) : @"⇥", @(kVK_Delete) : @"⌫", @(kVK_ForwardDelete) : @"⌦", @(kVK_Escape) : @"⎋", @(kVK_ANSI_KeypadEnter) : @"⌤",
        @(kVK_LeftArrow) : @"←", @(kVK_RightArrow) : @"→", @(kVK_UpArrow) : @"↑", @(kVK_DownArrow) : @"↓", @(kVK_Home) : @"↖", @(kVK_End) : @"↘", @(kVK_PageUp) : @"⇞", @(kVK_PageDown) : @"⇟",
        @(kVK_F1) : @"F1", @(kVK_F2) : @"F2", @(kVK_F3) : @"F3", @(kVK_F4) : @"F4", @(kVK_F5) : @"F5", @(kVK_F6) : @"F6", @(kVK_F7) : @"F7", @(kVK_F8) : @"F8", @(kVK_F9) : @"F9", @(kVK_F10) : @"F10",
        @(kVK_F11) : @"F11", @(kVK_F12) : @"F12", @(kVK_F13) : @"F13", @(kVK_F14) : @"F14", @(kVK_F15) : @"F15", @(kVK_F16) : @"F16", @(kVK_F17) : @"F17", @(kVK_F18) : @"F18", @(kVK_F19) : @"F19", @(kVK_F20) : @"F20"};
    if (names[@(code)]) return names[@(code)];
    NSString *t = typed_by(code);
    if (!t.length) return [NSString stringWithFormat:@"touche %u", code];
    return code >= kVK_ANSI_KeypadDecimal && code <= kVK_ANSI_Keypad9 ? [t stringByAppendingString:@" (keypad)"] : t;
}

// `*code`: UINT32_MAX without a key. False if a part is unreadable.
static BOOL decode(NSString *s, UInt32 *mods, UInt32 *code) {
    *mods = 0;
    *code = UINT32_MAX;
    if (!s.length) return YES;
    for (NSString *m in [s.lowercaseString componentsSeparatedByString:@"+"]) {
        if ([m isEqualToString:@"cmd"]) *mods |= cmdKey;
        else if ([m isEqualToString:@"shift"] || [m isEqualToString:@"maj"]) *mods |= shiftKey;
        else if ([m isEqualToString:@"alt"] || [m isEqualToString:@"option"]) *mods |= optionKey;
        else if ([m isEqualToString:@"ctrl"]) *mods |= controlKey;
        else if ((*code = code_of(m)) == UINT32_MAX) return NO;
    }
    return YES;
}
// "⌃⌥⇧⌘D", in the order of macOS menus, for the current layout.
size_t yp_shortcut_label(const uint8_t *p, size_t n, uint8_t *o, size_t no) {
    @autoreleasepool {
        UInt32 mods, code;
        if (!decode(to_string(p, n), &mods, &code)) return 0;
        NSString *s = [NSString stringWithFormat:@"%@%@%@%@%@", mods & controlKey ? @"⌃" : @"", mods & optionKey ? @"⌥" : @"", mods & shiftKey ? @"⇧" : @"", mods & cmdKey ? @"⌘" : @"", code == UINT32_MAX ? @"" : name_of(code)];
        size_t l = strlen(s.UTF8String);
        if (l > no) return 0;
        memcpy(o, s.UTF8String, l);
        return l;
    }
}

// ---- Setting it --------------------------------------------------------------------------
static EventHotKeyRef gRef;
static void withdraw(void) {
    if (gRef) UnregisterEventHotKey(gRef);
    gRef = NULL;
}
static OSStatus pressed(EventHandlerCallRef h, EventRef e, void *c) {
    EventHotKeyID id;
    if (GetEventParameter(e, kEventParamDirectObject, typeEventHotKeyID, NULL, sizeof id, NULL, &id) || id.signature != 'YaBl') return eventNotHandledErr;
    yp_event(YP_SHORTCUT, 0, "");
    return noErr;
}
// 0 = set; 1 = unreadable, and the previous one stays; otherwise the Carbon error code (-9878: taken).
int32_t yp_shortcut(const uint8_t *p, size_t n) {
    @autoreleasepool {
        static EventHandlerRef placer;
        UInt32 mods, code;
        if (!decode(to_string(p, n), &mods, &code) || code == UINT32_MAX) return 1;
        if (!placer) {
            EventTypeSpec t = {kEventClassKeyboard, kEventHotKeyPressed};
            InstallEventHandler(GetApplicationEventTarget(), pressed, 1, &t, NULL, &placer);
        }
        withdraw();
        return RegisterEventHotKey(code, mods, (EventHotKeyID){'YaBl', 1}, GetApplicationEventTarget(), 0, &gRef);
    }
}
// Proof: the Carbon event the system would send, posted to our app only.
void yp_shortcut_simulate(void) {
    EventRef e;
    EventHotKeyID id = {'YaBl', 1};
    if (CreateEvent(NULL, kEventClassKeyboard, kEventHotKeyPressed, GetCurrentEventTime(), kEventAttributeNone, &e)) return;
    SetEventParameter(e, kEventParamDirectObject, typeEventHotKeyID, sizeof id, &id);
    SendEventToEventTarget(e, GetApplicationEventTarget());
    ReleaseEvent(e);
}

// ---- Reading one -------------------------------------------------------------------------
// Blood takes keys straight out of the app's queue: a local event monitor, which `sendEvent:` calls,
// would never see them. So the queue itself is read here, while a capture lasts.
//
// The combination counts once released: set while its key is still down, it would fire at the next repeat.
static BOOL gCapture;
static NSString *gHeld;            // combination whose key is down; nil: none
static UInt16 gCode;

static NSString *combination(NSEventModifierFlags f, int code) {
    NSMutableArray<NSString *> *o = [NSMutableArray array];
    if (f & NSEventModifierFlagControl) [o addObject:@"ctrl"];
    if (f & NSEventModifierFlagOption) [o addObject:@"alt"];
    if (f & NSEventModifierFlagShift) [o addObject:@"shift"];
    if (f & NSEventModifierFlagCommand) [o addObject:@"cmd"];
    if (code >= 0) [o addObject:[NSString stringWithFormat:@"k%d", code]];
    return [o componentsJoinedByString:@"+"];
}
static void release_it(void) {
    yp_event(YP_CAPTURE, 1, gHeld.UTF8String);
    gHeld = nil;
}
static BOOL bare(NSEventModifierFlags f) { return !(f & (NSEventModifierFlagControl | NSEventModifierFlagOption | NSEventModifierFlagShift | NSEventModifierFlagCommand)); }
// True if the event is ours and must go no further.
static BOOL take(NSEvent *e) {
    NSEventModifierFlags f = e.modifierFlags;
    if (e.type == NSEventTypeKeyDown) {
        if (e.isARepeat) return YES;
        gCode = e.keyCode;
        gHeld = combination(f, gCode);
        yp_event(YP_CAPTURE, 0, gHeld.UTF8String);
        return YES;
    }
    if (e.type == NSEventTypeKeyUp && gHeld && e.keyCode == gCode) {
        release_it();
        if (bare(e.modifierFlags)) yp_event(YP_CAPTURE, 0, "");
        return YES;
    }
    if (e.type == NSEventTypeFlagsChanged) {
        // macOS may keep the key's release to itself while Cmd is down.
        if (gHeld && bare(f)) release_it();
        // An empty one says that nothing is held any more.
        if (!gHeld) yp_event(YP_CAPTURE, 0, combination(f, -1).UTF8String);
    }
    return NO;
}
typedef NSEvent *(*Next)(id, SEL, NSEventMask, NSDate *, NSRunLoopMode, BOOL);
static Next gNext;
static NSEvent *next_event(id app, SEL s, NSEventMask m, NSDate *until, NSRunLoopMode mode, BOOL dequeue) {
    NSEvent *e = gNext(app, s, m, until, mode, dequeue);
    return e && gCapture && dequeue && take(e) ? nil : e;
}
// While it lasts, every key pressed in our panel comes back as YP_CAPTURE, and the shortcut is withdrawn
// so that it can be typed too. Afterwards, the caller sets one again.
void yp_capture(uint32_t is_active) {
    if (is_active && !gNext) {
        Method m = class_getInstanceMethod(NSApplication.class, @selector(nextEventMatchingMask:untilDate:inMode:dequeue:));
        gNext = (Next)method_getImplementation(m);
        method_setImplementation(m, (IMP)next_event);
    }
    gCapture = is_active != 0;
    gHeld = nil;
    if (gCapture) withdraw();
}
