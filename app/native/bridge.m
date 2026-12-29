// Log, messages to the UI loop, panel keyboard and mouse, screens.
#import <AppKit/AppKit.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
#include "bridge.h"

extern void *blood_mac_nswindow(uint64_t host);
// `UiImeCursor` from pkg/ui/host/abi.blood.
typedef struct { float x, y, w, h; uint32_t start, end, is_active, empty; } InputCursor;
extern uint64_t blood_ui_set_ime_cursor(uint64_t host, const InputCursor *c, uint64_t n);

@interface NSObject (YadaPanel)
- (void)setAllowsKey:(BOOL)v;                    // UiPanel from pkg/ui/mac/shell_mac.m
@end

static NSString *to_string(const uint8_t *p, size_t n) { return [[NSString alloc] initWithBytes:p length:n encoding:NSUTF8StringEncoding] ?: @""; }

double yp_now(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) * 1e-9; }

static double gDeparture;
static void ensure_log_file(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // When launched from Spotlight, Finder or Open at login, stderr is /dev/null (a non-tty
        // character device). Redirect it to ~/Library/Logs/yada.log; leave CLI, run-app.sh and
        // trials untouched.
        struct stat st;
        if (isatty(STDERR_FILENO) || fstat(STDERR_FILENO, &st) != 0 || !S_ISCHR(st.st_mode)) return;
        if (![NSBundle.mainBundle.bundlePath.pathExtension isEqualToString:@"app"]) return;
        NSString *dir = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Logs"];
        [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *path = [dir stringByAppendingPathComponent:@"yada.log"];
        struct stat lst;
        int flags = O_WRONLY | O_CREAT | ((stat(path.fileSystemRepresentation, &lst) == 0 && lst.st_size > (1 << 20)) ? O_TRUNC : O_APPEND);
        int fd = open(path.fileSystemRepresentation, flags, 0600);
        if (fd >= 0) {
            dup2(fd, STDERR_FILENO);
            close(fd);
            setvbuf(stderr, NULL, _IOLBF, 0);
        }
    });
}
void yp_log_c(const char *msg) {
    ensure_log_file();
    if (!gDeparture) gDeparture = yp_now();
    fprintf(stderr, "[yada %8.3f] %s\n", yp_now() - gDeparture, msg);
}
void yp_log(const uint8_t *p, size_t n) { @autoreleasepool { yp_log_c(to_string(p, n).UTF8String); } }

// ---- Messages between threads ------------------------------------------------------------
static int gPipe[2] = {-1, -1};
static NSLock *gLock;
static NSMutableArray<NSArray *> *gQueue;

__attribute__((constructor)) static void open_pipe(void) {
    gLock = [NSLock new];
    gQueue = [NSMutableArray array];
    if (pipe(gPipe)) return;
    for (int i = 0; i < 2; i++) {
        fcntl(gPipe[i], F_SETFL, O_NONBLOCK);
        fcntl(gPipe[i], F_SETFD, FD_CLOEXEC);
    }
}
int32_t yp_wakeup_fd(void) { return gPipe[0]; }
void yp_wake_up(void) { ssize_t r = write(gPipe[1], "x", 1); (void)r; }   // full = already awake
void yp_wakeup_drain(void) { char b[256]; while (read(gPipe[0], b, sizeof b) == sizeof b) {} }

void yp_event(int32_t type, int32_t number, const char *text) {
    @autoreleasepool {
        [gLock lock];
        [gQueue addObject:@[@(type), @(number), @(text ?: "")]];
        [gLock unlock];
        yp_wake_up();
    }
}
// Returns the type (0: nothing); `o` receives the text, `n[0]` the number, `n[1]` the text length.
int32_t yp_next_event(int32_t *n, size_t nn, uint8_t *o, size_t no) {
    @autoreleasepool {
        [gLock lock];
        NSArray *e = gQueue.firstObject;
        if (e) [gQueue removeObjectAtIndex:0];
        [gLock unlock];
        if (!e || nn < 2) return 0;
        const char *s = [e[2] UTF8String];
        size_t l = MIN(strlen(s), no);
        memcpy(o, s, l);
        n[0] = [e[1] intValue];
        n[1] = (int32_t)l;
        return [e[0] intValue];
    }
}

// ---- Application and panel ---------------------------------------------------------------
// pkg/ui makes the app "Regular" on the first window: Yada wants neither Dock icon nor menu.
void yp_accessory(void) {
    if (NSApp.activationPolicy != NSApplicationActivationPolicyAccessory) [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
}

static NSWindow *panel(uint64_t host) { return (__bridge NSWindow *)blood_mac_nswindow(host); }

// Gives the panel the keyboard without activating the app (the target window keeps its active
// title bar), or denies it. The keyboard is only truly given back once the panel is gone.
uint32_t yp_keyboard(uint64_t host, uint32_t is_active) {
    @autoreleasepool {
        NSWindow *w = panel(host);
        if (!w || ![w respondsToSelector:@selector(setAllowsKey:)]) return 0;
        [(id)w setAllowsKey:is_active != 0];
        // Without an input cursor, Blood bypasses composition: no ^ + e, no IME. Only its own text
        // fields enable it; our editor does so here.
        InputCursor c = {w.frame.size.width / 2, w.frame.size.height - 120, 1.5f, 18, 0, 0, is_active != 0, 0};
        blood_ui_set_ime_cursor(host, &c, 1);
        if (is_active) {
            [w makeKeyWindow];
            for (NSView *v in w.contentView.subviews) if (v.acceptsFirstResponder && [w makeFirstResponder:v]) break;
            if (w.firstResponder == w && w.contentView.acceptsFirstResponder) [w makeFirstResponder:w.contentView];
        } else if (w.isKeyWindow) {
            [w resignKeyWindow];
        }
        return w.isKeyWindow;
    }
}
// Screen locked: loginwindow keeps the keyboard, no window can take it.
uint32_t yp_locked(void) {
    NSDictionary *d = CFBridgingRelease(CGSessionCopyCurrentDictionary());
    return [d[@"CGSSessionScreenIsLocked"] boolValue];
}
uint32_t yp_has_keyboard(uint64_t host) { return panel(host).isKeyWindow; }

// Clickable zones (x, y, w, h in window points). Elsewhere, the mouse passes through. Empty:
// everything passes through. The window switches according to the pointer position.
static NSData *gZones;
static uint64_t gHostMouse;
static void follow_mouse(void) {
    NSWindow *w = panel(gHostMouse);
    if (!w) return;
    NSPoint p = NSEvent.mouseLocation;
    float x = p.x - w.frame.origin.x, y = NSMaxY(w.frame) - p.y;
    BOOL within = NO;
    const float *z = gZones.bytes;
    for (NSUInteger i = 0; i + 3 < gZones.length / 4; i += 4) within |= x >= z[i] && y >= z[i + 1] && x < z[i] + z[i + 2] && y < z[i + 1] + z[i + 3];
    if (w.ignoresMouseEvents == within) w.ignoresMouseEvents = !within;
}
void yp_zones(uint64_t host, const float *z, size_t n) {
    @autoreleasepool {
        static id global, local;
        gHostMouse = host;
        gZones = [NSData dataWithBytes:z length:n * 4];
        if (n && !global) {
            NSEventMask m = NSEventMaskMouseMoved | NSEventMaskLeftMouseDragged;
            global = [NSEvent addGlobalMonitorForEventsMatchingMask:m handler:^(NSEvent *e) { follow_mouse(); }];
            local = [NSEvent addLocalMonitorForEventsMatchingMask:m handler:^NSEvent *(NSEvent *e) { follow_mouse(); return e; }];
        } else if (!n && global) {
            [NSEvent removeMonitor:global];
            [NSEvent removeMonitor:local];
            global = local = nil;
        }
        follow_mouse();
    }
}

uint32_t yp_dark(void) {
    @autoreleasepool {
        return [[NSApp.effectiveAppearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]] isEqualToString:NSAppearanceNameDarkAqua];
    }
}

// Screen containing (x, y), in global coordinates with the origin at the top left of the main
// screen; otherwise the main screen. o = x, y, w, h, height taken at the bottom (Dock), then the
// bottom of the screen in AppKit coordinates (origin at the bottom left).
void yp_screen(float x, float y, float *o, size_t n) {
    @autoreleasepool {
        if (n < 6) return;
        CGFloat H = NSMaxY(NSScreen.screens.firstObject.frame);
        NSScreen *s = NSScreen.screens.firstObject;
        for (NSScreen *e in NSScreen.screens) if (NSPointInRect(NSMakePoint(x, H - y), e.frame)) s = e;
        NSRect f = s.frame, v = s.visibleFrame;
        o[0] = f.origin.x; o[1] = H - NSMaxY(f); o[2] = f.size.width; o[3] = f.size.height; o[4] = v.origin.y - f.origin.y; o[5] = f.origin.y;
    }
}

// Same screen description, for the one the pointer is on.
void yp_pointer_screen(float *o, size_t n) {
    NSPoint s = NSEvent.mouseLocation;
    yp_screen(s.x, NSMaxY(NSScreen.screens.firstObject.frame) - s.y, o, n);
}

// ---- Trials and clipboard ----------------------------------------------------------------
// Proof: a keystroke placed in our own app's queue (never the system's). Blood reads keys from
// that queue: `sendEvent:` would hide them from it.
// `mods`: NSEventModifierFlags.
void yp_simulated_keystroke(uint64_t host, const uint8_t *p, size_t n, uint32_t code, uint64_t mods) {
    @autoreleasepool {
        NSWindow *w = panel(host);
        NSString *s = to_string(p, n);
        for (int bottom = 1; bottom >= 0; bottom--)
            [NSApp postEvent:[NSEvent keyEventWithType:bottom ? NSEventTypeKeyDown : NSEventTypeKeyUp location:NSZeroPoint modifierFlags:mods timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber context:nil characters:s charactersIgnoringModifiers:s isARepeat:NO keyCode:code] atStart:NO];
    }
}

// Proof: a click in our panel, in window points, through the same queue. The pointer does not move.
void yp_simulated_click(uint64_t host, float x, float y) {
    @autoreleasepool {
        NSWindow *w = panel(host);
        for (int bottom = 1; bottom >= 0; bottom--)
            [NSApp postEvent:[NSEvent mouseEventWithType:bottom ? NSEventTypeLeftMouseDown : NSEventTypeLeftMouseUp location:NSMakePoint(x, w.frame.size.height - y) modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber context:nil eventNumber:0 clickCount:1 pressure:bottom] atStart:NO];
    }
}

// Clipboard, for pasting into our own editing field.
size_t yp_clipboard(uint8_t *o, size_t no) {
    @autoreleasepool {
        const char *s = [NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString].UTF8String ?: "";
        size_t n = strlen(s);
        if (n > no) for (n = no; n && (s[n] & 0xC0) == 0x80; n--) {}
        memcpy(o, s, n);
        return n;
    }
}
