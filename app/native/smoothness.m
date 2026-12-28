// Measures real smoothness: the time each frame reached the screen (the drawable's
// `presentedTime`, not the commit time), and the cost of each stage.
// When off, it costs nothing: no hook, no memory. See `--smoothness` and `YADA_SMOOTHNESS`.
#import <AppKit/AppKit.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#include <os/lock.h>
#include "bridge.h"
#include "smoothness.h"
#include "cadence.h"

extern void *blood_mac_nswindow(uint64_t host);

// Stages marked by the loop (0 to 3), then by the rendering (4 to 7).
enum { E_WAKEUP, E_SESSION, E_THEME, E_SUBMITTED, E_DRAWABLE, E_DRAWABLE_OK, E_RENDERED, E_RENDER_END, E_NB };
typedef struct {
    double e[E_NB];
    double text, masks, gpu0, gpu1, presented;       // presented: 0 in flight, -1 dropped
    double t;                                          // animation clock
    Tick b;                                       // display tick that asked for it
    double waiting;                                    // start of the wait for that tick
    int phase, rest, resume, nmasks;
    float age;
} Image;
#define MAX_FRAMES 40000

int gSmoothness;
static Image *gI;
static int gN, gStart;
static BOOL gOff;                                     // off screen: neither drawable nor presentation
static BOOL gFresh;                                    // a submitted frame is waiting for its drawable
static Image gCurrent;
static os_unfair_lock gV = OS_UNFAIR_LOCK_INIT;
static double gPeriod;
static CAMetalLayer *gLayer;
static IMP gNext;

static double here(void) { return CACurrentMediaTime(); }

// Lock held.
static int create(double a, double b) {
    int i = gN++;
    gI[i] = gCurrent;
    if (!gFresh) { gI[i].resume = 1; gI[i].e[E_SUBMITTED] = a; }          // same operation list drawn again
    gI[i].e[E_DRAWABLE] = a;
    gI[i].e[E_DRAWABLE_OK] = b;
    gFresh = NO;
    return i;
}

static id<CAMetalDrawable> next_drawable(CAMetalLayer *c, SEL s) {
    if (c != gLayer || gN >= MAX_FRAMES) return ((id(*)(id, SEL))gNext)(c, s);
    double a = here();
    id<CAMetalDrawable> d = ((id(*)(id, SEL))gNext)(c, s);
    double b = here();
    if (!d) return d;
    os_unfair_lock_lock(&gV);
    int i = create(a, b);
    os_unfair_lock_unlock(&gV);
    [d addPresentedHandler:^(id<MTLDrawable> p) {
        double t = p.presentedTime;
        os_unfair_lock_lock(&gV);
        gI[i].presented = t > 0 ? t : -1;
        os_unfair_lock_unlock(&gV);
    }];
    return d;
}

static CAMetalLayer *layer(NSView *v) {
    if ([v.layer isKindOfClass:CAMetalLayer.class]) return (CAMetalLayer *)v.layer;
    for (NSView *f in v.subviews) { CAMetalLayer *c = layer(f); if (c) return c; }
    return nil;
}

// 1: ready; 0: display off or locked, nothing would be presented. `off`: no window, frames
// rendered into a full-size texture, paced by the real display.
uint32_t yt_smoothness_open(uint64_t host, uint32_t off) {
    @autoreleasepool {
        NSWindow *w = (__bridge NSWindow *)blood_mac_nswindow(host);
        NSDictionary *d = CFBridgingRelease(CGSessionCopyCurrentDictionary());
        NSScreen *s = w.screen ?: NSScreen.screens.firstObject;
        CGDirectDisplayID e = [s.deviceDescription[@"NSScreenNumber"] unsignedIntValue] ?: CGMainDisplayID();
        if (!d || [d[@"CGSSessionScreenIsLocked"] boolValue] || CGDisplayIsAsleep(e)) return 0;
        gPeriod = s.minimumRefreshInterval > 0 ? s.minimumRefreshInterval : 1.0 / MAX(s.maximumFramesPerSecond, 60);
        gI = calloc(MAX_FRAMES, sizeof *gI);
        gOff = off != 0;
        if (!gOff) {
            gLayer = w ? layer(w.contentView) : nil;
            if (!gLayer) return 0;
            Method m = class_getInstanceMethod(CAMetalLayer.class, @selector(nextDrawable));
            gNext = method_setImplementation(m, (IMP)next_drawable);
        }
        gSmoothness = 1;
        yp_log_c([NSString stringWithFormat:@"smoothness%@: display \"%@\" at %.2f Hz", gOff ? @" OFF SCREEN" : @"", s.localizedName, 1 / gPeriod].UTF8String);
        return 1;
    }
}

void yt_smoothness_stage(uint32_t k) {
    if (!gSmoothness || k > E_SUBMITTED) return;
    if (k == E_WAKEUP) gCurrent = (Image){.waiting = yt_cadence_waiting()};
    gCurrent.e[k] = here();
    if (k == E_SUBMITTED) gFresh = YES;
}
// `rest`: the app wants one more frame right after this one.
void yt_smoothness_frame(double t, uint32_t phase, float age, uint32_t rest) {
    if (!gSmoothness) return;
    gCurrent.t = t;
    gCurrent.phase = phase;
    gCurrent.age = age;
    gCurrent.rest = rest;
    gCurrent.b = yt_cadence_beat();
}
void yt_smoothness_text(double s, double masks, int n) { gCurrent.text += s; gCurrent.masks += masks; gCurrent.nmasks += n; }

void yt_smoothness_rendered(id<MTLCommandBuffer> cb, int end) {
    if (!gSmoothness || gN >= MAX_FRAMES) return;
    os_unfair_lock_lock(&gV);
    if (gOff && !end) create(here(), here());
    int i = gN - 1;
    if (i < 0) { os_unfair_lock_unlock(&gV); return; }
    gI[i].e[end ? E_RENDER_END : E_RENDERED] = here();
    // Masks are also made during replay, after the copy taken at the drawable.
    if (!gI[i].resume) { gI[i].text = gCurrent.text; gI[i].masks = gCurrent.masks; gI[i].nmasks = gCurrent.nmasks; }
    os_unfair_lock_unlock(&gV);
    if (end) return;
    [cb addCompletedHandler:^(id<MTLCommandBuffer> c) {
        os_unfair_lock_lock(&gV);
        gI[i].gpu0 = c.GPUStartTime;
        gI[i].gpu1 = c.GPUEndTime;
        // Off screen, the deadline replaces the presentation: when the frame would have been
        // displayed, WindowServer not counted. The first refresh after the computation ends.
        if (gOff) {
            double v = gI[i].b.target;
            while (v > 0 && v < c.GPUEndTime) v += gPeriod;
            gI[i].presented = v > 0 ? v : c.GPUEndTime;
        }
        os_unfair_lock_unlock(&gV);
    }];
}

// ---- Report ------------------------------------------------------------------------------
static int increasing(const void *a, const void *b) { double x = *(const double *)a, y = *(const double *)b; return (x > y) - (x < y); }
static double percentile(double *v, int n, double p) { return n ? v[MIN(n - 1, (int)(p * n))] : 0; }

static void line(NSMutableString *o, NSString *name, double *v, int n) {
    double s = 0;
    for (int i = 0; i < n; i++) s += v[i];
    qsort(v, n, sizeof *v, increasing);
    [o appendFormat:@"  %@ avg %6.2f   p50 %6.2f   p95 %6.2f   p99 %6.2f   max %7.2f ms\n", [name stringByPaddingToLength:34 withString:@" " startingAtIndex:0], n ? s / n * 1e3 : 0, percentile(v, n, .5) * 1e3, percentile(v, n, .95) * 1e3, percentile(v, n, .99) * 1e3, n ? v[n - 1] * 1e3 : 0];
}

// Report since the previous one, on stderr. Returns 1 if the target is met, 0 otherwise.
// Only intervals where the app wanted one more frame count: an intended pause (overlay hidden,
// editing with nothing moving) is not a missed frame.
uint32_t yt_smoothness_report(const uint8_t *name, size_t nn) {
    @autoreleasepool {
        if (!gSmoothness) return 0;
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];     // last presentations
        os_unfair_lock_lock(&gV);
        int from = gStart, n = gN - from;
        Image *im = malloc(MAX(n, 1) * sizeof *im);
        memcpy(im, gI + from, n * sizeof *im);
        gStart = gN;
        os_unfair_lock_unlock(&gV);
        double *v = malloc(MAX(n, 1) * sizeof *v);
        int k = 0, missed = 0, expected = 0, dropped = 0, resumes = 0, frozen = 0, masks = 0;
        double duration = 0;
        NSMutableString *o = [NSMutableString string], *worst = [NSMutableString string];
        for (int i = 0; i < n; i++) { dropped += im[i].presented <= 0; resumes += im[i].resume; masks += im[i].nmasks; }
        for (int i = 0, j; i < n; i = j) {
            BOOL pause = NO;                            // an empty frame removed the overlay in between
            for (j = i + 1; j < n && im[j].presented <= 0; j++) pause |= !im[j].rest;
            if (j >= n || im[i].presented <= 0 || !im[i].rest || pause) continue;
            double d = im[j].presented - im[i].presented;
            int step = MAX(1, (int)lround(d / gPeriod));
            expected += step;
            missed += step - 1;
            duration += d;
            v[k++] = d;
            frozen += im[j].t == im[i].t;
            // Who missed: the clock did not tick, the loop was not back waiting for it, or the frame dragged.
            if (step > 1) [worst appendFormat:@"    [%@] %5.1f ms before frame %d (phase %d, %.3f s): wakeup→session %.1f, theme %.1f, tree %.1f, drawable %.1f, encoding %.1f, of which text %.1f (%d masks); GPU %.1f\n", im[j].b.n == im[i].b.n + 1 && im[j].b.received - im[i].b.received > 1.5 * gPeriod ? @"clock" : im[j].waiting > im[i].b.received + gPeriod ? @"loop" : @"frame", d * 1e3, j, im[j].phase, im[j].age,
                (im[j].e[E_SESSION] - im[j].e[E_WAKEUP]) * 1e3, (im[j].e[E_THEME] - im[j].e[E_SESSION]) * 1e3, (im[j].e[E_DRAWABLE] - im[j].e[E_SUBMITTED]) * 1e3, (im[j].e[E_DRAWABLE_OK] - im[j].e[E_DRAWABLE]) * 1e3, (im[j].e[E_RENDER_END] - im[j].e[E_RENDERED]) * 1e3, im[j].text * 1e3, im[j].nmasks, (im[j].gpu1 - im[j].gpu0) * 1e3];
        }
        if (gOff) [o appendString:@"\nOFF SCREEN: computed deadlines, WindowServer and real presentation not measured."];
        [o appendFormat:@"\n── Smoothness · %@ ── period %.2f ms\n", [[NSString alloc] initWithBytes:name length:nn encoding:NSUTF8StringEncoding], gPeriod * 1e3];
        [o appendFormat:@"  %d frames %@ in %.1f s of animation: %.1f frames/s\n", k, gOff ? @"ready" : @"presented", duration, duration > 0 ? k / duration : 0];
        line(o, gOff ? @"interval between deadlines" : @"interval between presentations", v, k);
        double p95 = percentile(v, k, .95), rate = expected ? 100.0 * missed / expected : 100;
        [o appendFormat:@"  missed %d of %d (%.2f %%) · dropped %d · redrawn unchanged %d · frozen clock %d · text masks computed %d\n", missed, expected, rate, dropped, resumes, frozen, masks];
        // Jerk: how far the animation advances against how far the screen does, frame to frame.
        int c = 0;
        for (int i = 0, j; i < n; i = j) {
            BOOL pause = NO;
            for (j = i + 1; j < n && im[j].presented <= 0; j++) pause |= !im[j].rest;
            if (j < n && im[i].presented > 0 && im[i].rest && !pause) v[c++] = fabs((im[j].t - im[i].t) - (im[j].presented - im[i].presented));
        }
        line(o, @"jerk (|Δclock − Δscreen|)", v, c);
        #define RUN_LENGTH(title, expr) c = 0; for (int i = 0; i < n; i++) { Image x = im[i]; if (!x.resume && x.e[E_RENDER_END] > 0 && x.presented > 0) v[c++] = (expr); } line(o, title, v, c)
        RUN_LENGTH(@"target time → screen", x.b.target > x.b.received ? x.presented - x.b.target : 0);
        RUN_LENGTH(@"tick → loop", x.b.n ? x.e[E_WAKEUP] - x.b.received : 0);
        RUN_LENGTH(@"CPU wakeup, session", x.e[E_SESSION] - x.e[E_WAKEUP]);
        RUN_LENGTH(@"CPU theme", x.e[E_THEME] - x.e[E_SESSION]);
        RUN_LENGTH(@"CPU list submission", x.e[E_SUBMITTED] - x.e[E_THEME]);
        RUN_LENGTH(@"CPU UI tree", x.e[E_DRAWABLE] - x.e[E_SUBMITTED]);
        RUN_LENGTH(@"waiting for the drawable", x.e[E_DRAWABLE_OK] - x.e[E_DRAWABLE]);
        RUN_LENGTH(@"CPU encoding", x.e[E_RENDER_END] - x.e[E_RENDERED]);
        RUN_LENGTH(@"  of which CoreText (all stages)", x.text);
        RUN_LENGTH(@"  of which text masks", x.masks);
        RUN_LENGTH(@"GPU", x.gpu1 - x.gpu0);
        if (!gOff) { RUN_LENGTH(@"GPU end → screen", x.presented - x.gpu1); }
        BOOL ok = k > 30 && p95 <= 1.2 * gPeriod && rate < 1;
        [o appendFormat:@"  target%@ (p95 ≤ %.1f ms, missed < 1 %%): %@\n", gOff ? @" (compute only)" : @"", 1.2 * gPeriod * 1e3, ok ? @"MET" : @"MISSED"];
        if (missed && getenv("YADA_SMOOTHNESS_DETAIL")) [o appendFormat:@"  late frames:\n%@", worst];
        fputs(o.UTF8String, stderr);
        const char *f = getenv("YADA_SMOOTHNESS_CSV");
        FILE *s = f ? fopen(f, "a") : NULL;
        if (s) {
            for (int i = 0; i < n; i++) {
                fprintf(s, "%.*s,%d,%d,%.4f,%d,%d,%.6f,%.6f", (int)nn, name, i, im[i].phase, im[i].age, im[i].rest, im[i].resume, im[i].t, im[i].presented);
                for (int q = 0; q < E_NB; q++) fprintf(s, ",%.6f", im[i].e[q]);
                fprintf(s, ",%.6f,%.6f,%.6f,%llu,%.6f,%.6f,%.6f\n", im[i].gpu0, im[i].gpu1, im[i].text, im[i].b.n, im[i].b.received, im[i].b.target, im[i].waiting);
            }
            fclose(s);
        }
        free(im);
        free(v);
        return ok;
    }
}

// Frames drawn since opening (at rest, this number must stop moving).
uint32_t yt_smoothness_total(void) { return (uint32_t)gN; }
