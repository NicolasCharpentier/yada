// The frame clock. `Shell.frame()` in pkg/ui restarts the loop at once: `nextDrawable` is then
// what holds it back, three frames pile up ahead (82 ms between the time drawn and the screen)
// and the time read on wakeup jitters. Here the loop waits for the display tick, one frame per
// tick, and draws the time at which that frame is due on screen.
#import <AppKit/AppKit.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#include <stdatomic.h>
#include <pthread.h>
#include "bridge.h"
#include "cadence.h"

extern void *blood_mac_nswindow(uint64_t host);
extern uint64_t blood_ui_watch_fd(uint64_t host, int32_t fd, uint32_t kind);
extern uint64_t blood_ui_rearm_fd(uint64_t watch);
extern int32_t yp_wakeup_fd(void);

static pthread_mutex_t gM = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t gC = PTHREAD_COND_INITIALIZER;
static Tick gB;                                    // last tick received
static uint64_t gSeen;                                    // last tick drawn
static CFRunLoopRef gTurn;                              // run loop of the clock thread
static CADisplayLink *gLink;                            // touched by that thread only
static CGDirectDisplayID gScreen;
static BOOL gRunning;

@interface YtClock : NSObject
@end
@implementation YtClock
- (void)pulse:(CADisplayLink *)l {
    pthread_mutex_lock(&gM);
    gB = (Tick){gB.n + 1, CACurrentMediaTime(), l.targetTimestamp, l.targetTimestamp - l.timestamp};
    pthread_cond_signal(&gC);
    pthread_mutex_unlock(&gM);
}
- (void)rotate {
    @autoreleasepool {
        [NSThread.currentThread setName:@"yada.clock"];
        [NSRunLoop.currentRunLoop addPort:[NSMachPort port] forMode:NSRunLoopCommonModes];
        pthread_mutex_lock(&gM);
        gTurn = (CFRunLoopRef)CFRetain(CFRunLoopGetCurrent());
        pthread_cond_signal(&gC);
        pthread_mutex_unlock(&gM);
    }
    CFRunLoopRun();
}
@end

static void on_clock(void (^b)(void)) {
    CFRunLoopPerformBlock(gTurn, kCFRunLoopCommonModes, b);
    CFRunLoopWakeUp(gTurn);
}

static YtClock *screen_clock(void) {
    static YtClock *h;
    if (h) return h;
    h = [YtClock new];
    NSThread *t = [[NSThread alloc] initWithTarget:h selector:@selector(rotate) object:nil];
    t.qualityOfService = NSQualityOfServiceUserInteractive;
    [t start];
    pthread_mutex_lock(&gM);
    while (!gTurn) pthread_cond_wait(&gC, &gM);
    pthread_mutex_unlock(&gM);
    return h;
}

static void follow(NSScreen *s) {
    CGDirectDisplayID id = [s.deviceDescription[@"NSScreenNumber"] unsignedIntValue];
    if (!s || id == gScreen) return;
    gScreen = id;
    YtClock *h = screen_clock();
    CADisplayLink *l = [s displayLinkWithTarget:h selector:@selector(pulse:)];
    // Always the native rate: 60, 75 or 120 Hz.
    float m = s.maximumFramesPerSecond;
    if (m > 0) l.preferredFrameRateRange = CAFrameRateRangeMake(fminf(60, m), m, m);
    on_clock(^{
        [gLink invalidate];
        gLink = l;
        l.paused = !gRunning;
        [l addToRunLoop:NSRunLoop.currentRunLoop forMode:NSRunLoopCommonModes];
    });
}

static void walk(BOOL on) {
    if (gRunning == on) return;
    gRunning = on;
    if (gTurn) on_clock(^{ gLink.paused = !on; });
}

// Waits for the next tick of the display the window is on and returns the target display time
// (0: first frame after a pause, to be drawn at once).
static double gWaiting;
double yt_cadence_waiting(void) { return gWaiting; }
double yt_cadence_wait(uint64_t host) {
    @autoreleasepool {
        gWaiting = CACurrentMediaTime();
        NSWindow *w = (__bridge NSWindow *)blood_mac_nswindow(host);
        follow(w.screen ?: NSScreen.screens.firstObject);
        BOOL start = !gRunning;
        walk(YES);
        pthread_mutex_lock(&gM);
        double target = 0;
        if (start) {
            gSeen = gB.n;
        } else {
            for (;;) {
                double here = CACurrentMediaTime();
                // A tick that has almost elapsed would miss its refresh and leave the queue one frame
                // late forever: aim for the next one.
                if (gB.n > gSeen && gB.target - here > 0.2 * gB.period) { target = gB.target; break; }
                struct timespec d = {0, 50000000};              // display off: carry on without it
                if (pthread_cond_timedwait_relative_np(&gC, &gM, &d)) break;
            }
            gSeen = gB.n;
        }
        pthread_mutex_unlock(&gM);
        return target;
    }
}

// Nothing moves any more: the clock stops, zero wakeups.
void yt_cadence_stop(void) { walk(NO); }

Tick yt_cadence_beat(void) {
    pthread_mutex_lock(&gM);
    Tick b = gB;
    pthread_mutex_unlock(&gM);
    return b;
}

// A window that has just been shown drops its first frames: macOS takes 60 to 120 ms to composite it.
// The app holds the animation on its first frame until the time returned here (0: not seen yet).
static IMP gNext;
static _Atomic double gSurfaced;
static _Atomic uint32_t gAppearance;                    // number of the appearance being watched for
static _Atomic BOOL gWatch;

static id<CAMetalDrawable> watch_for(CAMetalLayer *c, SEL s) {
    id<CAMetalDrawable> d = ((id(*)(id, SEL))gNext)(c, s);
    if (!d || !gWatch) return d;
    uint32_t n = gAppearance;
    [d addPresentedHandler:^(id<MTLDrawable> p) {
        if (p.presentedTime <= 0 || n != gAppearance || !gWatch) return;
        gSurfaced = p.presentedTime;
        gWatch = NO;
    }];
    return d;
}

void yt_appear(void) {
    if (!gNext) {
        Method m = class_getInstanceMethod(CAMetalLayer.class, @selector(nextDrawable));
        gNext = method_getImplementation(m);         // readable before the hook is used
        method_setImplementation(m, (IMP)watch_for);
    }
    gAppearance++;
    gSurfaced = 0;
    gWatch = YES;
}
double yt_surfaced(void) { return gSurfaced; }

// The wakeup pipe, watched without going through `Shell.fd`: there, a message marks the scene dirty
// and pkg/ui then presents one more frame, even with the overlay hidden. Call on every turn.
void yt_stay_awake(uint64_t host) {
    static uint64_t kept, meant_for;
    if (!host) return;
    if (meant_for == host && kept && blood_ui_rearm_fd(kept)) return;
    meant_for = host;
    kept = blood_ui_watch_fd(host, yp_wakeup_fd(), 0);
}

// Wakes the loop at that time (demo and measurement, overlay hidden).
void yt_wakeup_at(double t) {
    static double pose;
    double here = CACurrentMediaTime();
    if (t > here && t == pose) return;                   // already scheduled
    pose = t;
    double d = fmax(t - here, 0) + 0.0005;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(d * NSEC_PER_SEC)), dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ yp_wake_up(); });
}
