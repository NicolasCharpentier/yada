// The "canvas": the themes' rendering engine, sitting on pkg/ui's post-pass hook.
//
// For each frame, Blood hands over a flat list of operations (numbers + bytes, see
// src/canvas.blood); the hook replays it into Blood's command buffer, so it works on screen and
// off screen alike. Everything blends in encoded sRGB, like the mockups.
// Called on the main thread only.
#include <stdatomic.h>
#import <AppKit/AppKit.h>
#import <CoreText/CoreText.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#include <math.h>
#include <sys/stat.h>

typedef void (*UiMetalPostPassFn)(void *, void *, void *, void *, uint32_t, uint32_t, float);
extern void *blood_mac_nswindow(uint64_t host);
extern void blood_mac_set_post_pass(uint64_t host, UiMetalPostPassFn fn, void *ctx);
#include "bridge.h"
#include "smoothness.h"

// Time spent in CoreText during the frame, when smoothness is being measured.
typedef struct { double t; int mask; } Timer;
static void timer_end(Timer *c) {
    if (!gSmoothness) return;
    double d = CACurrentMediaTime() - c->t;
    yt_smoothness_text(d, c->mask ? d : 0, c->mask);
}
#define TIMER(m) __attribute__((cleanup(timer_end))) Timer timer = {gSmoothness ? CACurrentMediaTime() : 0, m}

enum { OP_GLOBALS = 1, OP_LAYER, OP_TEXT, OP_INTERFACE, OP_GROUP, OP_GROUP_END, OP_TRANSFORM, OP_CLIP, OP_FRAME };
#define MAX_PARAMS 256
#define LEVELS 5

// ---------------------------------------------------------------------------------------
// Resources and shaders
// ---------------------------------------------------------------------------------------
static id<MTLDevice> gDev;
static NSString *gRoot;                                             // contains canvas.metal and themes/
static NSMutableDictionary<NSString *, id> *gLibraries, *gPipes;          // NSNull = failed
static NSMutableDictionary<NSString *, NSNumber *> *gDates;
static uint32_t gErrors;
static NSString *gLastError = @"";

static void error(NSString *m) {
    gErrors++;
    gLastError = m;
    yp_log_c([@"canvas: " stringByAppendingString:m].UTF8String);
}

static NSString *to_string(const uint8_t *p, size_t n) {
    return [[NSString alloc] initWithBytes:p length:n encoding:NSUTF8StringEncoding] ?: @"";
}

static NSString *root(void) {
    if (gRoot) return gRoot;
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *env = NSProcessInfo.processInfo.environment[@"YADA_RESOURCES"];
    NSMutableArray *trials = [NSMutableArray array];
    if (env.length) [trials addObject:env];
    if (NSBundle.mainBundle.resourcePath) [trials addObject:NSBundle.mainBundle.resourcePath];
    [trials addObject:[fm.currentDirectoryPath stringByAppendingPathComponent:@"src"]];
    [trials addObject:[fm.currentDirectoryPath stringByAppendingPathComponent:@"app/src"]];
    [trials addObject:[NSBundle.mainBundle.executablePath.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"../src"]];
    for (NSString *e in trials)
        if ([fm fileExistsAtPath:[e stringByAppendingPathComponent:@"canvas.metal"]]) return gRoot = e;
    error([NSString stringWithFormat:@"canvas.metal not found (tried: %@)", [trials componentsJoinedByString:@", "]]);
    return gRoot = @"";
}

// The prefix before the dot is the theme's folder; "canvas" is the built-in library.
static NSArray<NSString *> *sources(NSString *batch) {
    NSString *r = root();
    NSMutableArray *a = [NSMutableArray arrayWithObject:[r stringByAppendingPathComponent:@"canvas.metal"]];
    if ([batch isEqualToString:@"canvas"]) return a;
    NSString *d = [[r stringByAppendingPathComponent:@"themes"] stringByAppendingPathComponent:batch];
    NSArray *l = [[NSFileManager.defaultManager contentsOfDirectoryAtPath:d error:nil] sortedArrayUsingSelector:@selector(compare:)];
    for (NSString *f in l) if ([f.pathExtension isEqualToString:@"metal"]) [a addObject:[d stringByAppendingPathComponent:f]];
    return a;
}

static double batch_date(NSString *batch) {
    double m = 0;
    for (NSString *f in sources(batch)) {
        struct stat s;
        if (stat(f.fileSystemRepresentation, &s) == 0) m = fmax(m, s.st_mtimespec.tv_sec + s.st_mtimespec.tv_nsec * 1e-9);
    }
    return m;
}

static id<MTLLibrary> library(NSString *batch) {
    id b = gLibraries[batch];
    if (b) return b == NSNull.null ? nil : b;
    NSMutableString *src = [NSMutableString string];
    for (NSString *f in sources(batch)) {
        NSString *s = [NSString stringWithContentsOfFile:f encoding:NSUTF8StringEncoding error:nil];
        if (s) [src appendFormat:@"#line 1 \"%@\"\n%@\n", f.lastPathComponent, s];
    }
    MTLCompileOptions *o = [MTLCompileOptions new];
    NSError *e = nil;
    id<MTLLibrary> l = [gDev newLibraryWithSource:src options:o error:&e];
    gDates[batch] = @(batch_date(batch));
    if (!l) error([NSString stringWithFormat:@"shaders \"%@\": %@", batch, e.localizedDescription]);
    gLibraries[batch] = l ?: (id)NSNull.null;
    return l;
}

static id<MTLRenderPipelineState> tier(NSString *name) {
    id c = gPipes[name];
    if (c) return c == NSNull.null ? nil : c;
    NSRange pt = [name rangeOfString:@"."];
    NSString *batch = pt.length ? [name substringToIndex:pt.location] : @"canvas";
    NSString *fn = pt.length ? [name substringFromIndex:pt.location + 1] : name;
    id<MTLFunction> f = [library(batch) newFunctionWithName:fn], v = [library(@"canvas") newFunctionWithName:@"canvas_vertex"];
    id<MTLRenderPipelineState> ps = nil;
    if (f && v) {
        MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
        d.vertexFunction = v;
        d.fragmentFunction = f;
        MTLRenderPipelineColorAttachmentDescriptor *a = d.colorAttachments[0];
        a.pixelFormat = MTLPixelFormatBGRA8Unorm;
        a.blendingEnabled = YES;
        a.sourceRGBBlendFactor = a.sourceAlphaBlendFactor = MTLBlendFactorOne;
        a.destinationRGBBlendFactor = a.destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
        NSError *e = nil;
        ps = [gDev newRenderPipelineStateWithDescriptor:d error:&e];
        if (!ps) error([NSString stringWithFormat:@"pipeline \"%@\": %@", name, e.localizedDescription]);
    } else if (gLibraries[batch] != NSNull.null) {
        error([NSString stringWithFormat:@"shader \"%@\" not found (CANVAS(%@) in themes/%@/*.metal?)", name, fn, batch]);
    }
    gPipes[name] = ps ?: (id)NSNull.null;
    return ps;
}

static void prepare(void) {
    if (gLibraries) return;
    gLibraries = [NSMutableDictionary dictionary];
    gPipes = [NSMutableDictionary dictionary];
    gDates = [NSMutableDictionary dictionary];
}

// Compiles all of a theme's shaders ahead of time: the first drop does not wait.
void yt_prepare(const uint8_t *p, size_t n) {
    @autoreleasepool {
        if (!gDev) gDev = MTLCreateSystemDefaultDevice();
        prepare();
        NSString *batch = to_string(p, n);
        for (NSString *f in library(batch).functionNames) if (![f hasPrefix:@"canvas_"]) tier([NSString stringWithFormat:@"%@.%@", batch, f]);
        for (NSString *f in library(@"canvas").functionNames) if (![f isEqualToString:@"canvas_vertex"]) tier(f);
    }
}

// ---------------------------------------------------------------------------------------
// Text
// ---------------------------------------------------------------------------------------
static NSMutableDictionary<NSString *, id> *gTypefaces;

static CGFloat weight_ct(float g) {
    static const float t[10] = {-0.8f, -0.8f, -0.6f, -0.4f, 0.0f, 0.23f, 0.3f, 0.4f, 0.56f, 0.62f};
    float x = fminf(fmaxf(g / 100.f, 0), 9);
    int i = (int)x;
    return i >= 9 ? t[9] : t[i] + (t[i + 1] - t[i]) * (x - i);
}

// "" / "système", "arrondi", "serif", "mono" (San Francisco variants and New York), or the name of
// an installed family ("Avenir Next").
static NSFont *typeface(NSString *name, float size, float weight) {
    if (!gTypefaces) gTypefaces = [NSMutableDictionary dictionary];
    NSString *id_key = [NSString stringWithFormat:@"%@|%.2f|%.0f", name, size, weight];
    NSFont *f = gTypefaces[id_key];
    if (f) return f;
    NSDictionary *styles = @{@"arrondi" : NSFontDescriptorSystemDesignRounded, @"serif" : NSFontDescriptorSystemDesignSerif, @"mono" : NSFontDescriptorSystemDesignMonospaced};
    BOOL sys = !name.length || [name isEqualToString:@"système"] || styles[name];
    if (sys) {
        f = [NSFont systemFontOfSize:size weight:weight_ct(weight)];
        if (styles[name]) f = [NSFont fontWithDescriptor:[f.fontDescriptor fontDescriptorWithDesign:styles[name]] ?: f.fontDescriptor size:size] ?: f;
    } else {
        NSFontDescriptor *d = [NSFontDescriptor fontDescriptorWithFontAttributes:@{NSFontFamilyAttribute : name, NSFontTraitsAttribute : @{NSFontWeightTrait : @(weight_ct(weight))}}];
        f = [NSFont fontWithDescriptor:d size:size];
        if (!f || [f.familyName caseInsensitiveCompare:name] != NSOrderedSame) {
            error([NSString stringWithFormat:@"font \"%@\" missing, using the system font instead", name]);
            f = [NSFont systemFontOfSize:size weight:weight_ct(weight)];
        }
    }
    gTypefaces[id_key] = f;
    return f;
}

static NSAttributedString *assign(NSString *s, NSFont *f, float letter_spacing) {
    NSMutableDictionary *a = [@{NSFontAttributeName : f, (id)kCTForegroundColorFromContextAttributeName : @YES} mutableCopy];
    // A letter spacing of 0 would turn off the font's kerning.
    if (letter_spacing != 0) a[NSKernAttributeName] = @(letter_spacing);
    return [[NSAttributedString alloc] initWithString:s attributes:a];
}

float yt_measure(const uint8_t *name, size_t nn, float size, float weight, float inter, const uint8_t *txt, size_t nt) {
    TIMER(0);
    @autoreleasepool {
        static NSCache *cache;
        if (!cache) { cache = [NSCache new]; cache.countLimit = 4096; }
        NSString *n = to_string(name, nn), *s = to_string(txt, nt);
        NSString *id_key = [NSString stringWithFormat:@"%@|%.2f|%.0f|%.2f|%@", n, size, weight, inter, s];
        NSNumber *v = [cache objectForKey:id_key];
        if (!v) {
            CTLineRef l = CTLineCreateWithAttributedString((CFAttributedStringRef)assign(s, typeface(n, size, weight), inter));
            v = @(CTLineGetTypographicBounds(l, NULL, NULL, NULL));
            CFRelease(l);
            [cache setObject:v forKey:id_key];
        }
        return v.floatValue;
    }
}

// ascent, descent, natural line height, x-height
void yt_metrics(const uint8_t *name, size_t nn, float size, float weight, float *o, size_t no) {
    TIMER(0);
    @autoreleasepool {
        NSFont *f = typeface(to_string(name, nn), size, weight);
        float v[4] = {f.ascender, -f.descender, f.ascender - f.descender + f.leading, f.xHeight};
        for (size_t i = 0; i < no && i < 4; i++) o[i] = v[i];
    }
}

static size_t bytes_of(NSString *s, NSUInteger u16) {
    return [[s substringToIndex:MIN(u16, s.length)] lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
}

// Breaks into lines: `o` receives the starting byte of each line. Returns the number of lines.
uint32_t yt_cut_text(const uint8_t *name, size_t nn, float size, float weight, float inter, const uint8_t *txt, size_t nt, float width, uint32_t *o, size_t no) {
    TIMER(0);
    @autoreleasepool {
        NSString *s = to_string(txt, nt);
        uint32_t n = 0;
        if (s.length) {
            CTTypesetterRef ts = CTTypesetterCreateWithAttributedString((CFAttributedStringRef)assign(s, typeface(to_string(name, nn), size, weight), inter));
            CFIndex i = 0;
            while (i < (CFIndex)s.length) {
                if (n < no) o[n] = (uint32_t)bytes_of(s, i);
                n++;
                CFIndex k = CTTypesetterSuggestLineBreak(ts, i, width);
                i += k > 0 ? k : 1;
            }
            CFRelease(ts);
        }
        if (!s.length || [s hasSuffix:@"\n"]) {
            if (n < no) o[n] = (uint32_t)nt;
            n++;
        }
        return n;
    }
}

// Abscissa of the cursor placed before byte `octet` of a line.
float yt_abscissa(const uint8_t *name, size_t nn, float size, float weight, float inter, const uint8_t *txt, size_t nt, uint32_t octet) {
    TIMER(0);
    @autoreleasepool {
        NSString *s = to_string(txt, nt);
        CTLineRef l = CTLineCreateWithAttributedString((CFAttributedStringRef)assign(s, typeface(to_string(name, nn), size, weight), inter));
        CGFloat x = CTLineGetOffsetForStringIndex(l, to_string(txt, MIN((size_t)octet, nt)).length, NULL);
        CFRelease(l);
        return x;
    }
}

// Byte closest to abscissa `x` of a line.
uint32_t yt_byte_at(const uint8_t *name, size_t nn, float size, float weight, float inter, const uint8_t *txt, size_t nt, float x) {
    TIMER(0);
    @autoreleasepool {
        NSString *s = to_string(txt, nt);
        CTLineRef l = CTLineCreateWithAttributedString((CFAttributedStringRef)assign(s, typeface(to_string(name, nn), size, weight), inter));
        CFIndex i = CTLineGetStringIndexForPosition(l, CGPointMake(x, 0));
        CFRelease(l);
        return i == kCFNotFound ? 0 : (uint32_t)bytes_of(s, i);
    }
}

@interface YtMask : NSObject {
  @public
    id<MTLTexture> tex;
    float width, height, asc, margin, wpt, hpt;
    uint64_t seen;
}
@end
@implementation YtMask
@end

static NSMutableDictionary<NSString *, YtMask *> *gMasks;
static uint64_t gImage;

// Box blur, two passes. The vertical pass advances by whole rows: the compiler vectorizes it, and
// it does not jump around in memory.
static void box_blur(float *restrict a, float *restrict b, float *restrict s, int w, int h, int r) {
    if (r < 1) return;
    float inv = 1.f / (2 * r + 1);
    for (int pass = 0; pass < 2; pass++) {
        for (int y = 0; y < h; y++) {
            float t = 0, *l = a + y * w, *o = b + y * w;
            for (int x = 0; x <= r && x < w; x++) t += l[x];
            for (int x = 0; x < w; x++) {
                o[x] = t * inv;
                if (x + r + 1 < w) t += l[x + r + 1];
                if (x - r >= 0) t -= l[x - r];
            }
        }
        memset(s, 0, w * 4);
        for (int y = 0; y <= r && y < h; y++) for (int x = 0; x < w; x++) s[x] += b[y * w + x];
        for (int y = 0; y < h; y++) {
            float *o = a + y * w;
            for (int x = 0; x < w; x++) o[x] = s[x] * inv;
            if (y + r + 1 < h) { const float *e = b + (y + r + 1) * w; for (int x = 0; x < w; x++) s[x] += e[x]; }
            if (y - r >= 0) { const float *e = b + (y - r) * w; for (int x = 0; x < w; x++) s[x] -= e[x]; }
        }
    }
}

// Squared distance, exact up to `r` pixels: the shader reads no further (3 pt), and searching that
// close vectorizes, unlike computing over the whole row.
static void distance2(float *restrict g, float *restrict t, int w, int h, int r) {
    for (int y = 0; y < h; y++) {
        float *o = t + y * w;
        memcpy(o, g + y * w, w * 4);
        for (int k = MAX(-r, -y); k <= MIN(r, h - 1 - y); k++) {
            const float *l = g + (y + k) * w;
            float c = k * k;
            for (int x = 0; x < w; x++) { float v = l[x] + c; o[x] = v < o[x] ? v : o[x]; }
        }
    }
    for (int y = 0; y < h; y++) {
        const float *l = t + y * w;
        float *o = g + y * w;
        memcpy(o, l, w * 4);
        for (int k = 1; k <= r; k++) {
            float c = k * k;
            for (int x = 0; x < w - k; x++) { float v = l[x + k] + c; o[x] = v < o[x] ? v : o[x]; }
            for (int x = k; x < w; x++) { float v = l[x - k] + c; o[x] = v < o[x] ? v : o[x]; }
        }
    }
}

static YtMask *mask(NSString *name, float size, float weight, float inter, NSString *s, float ech) {
    if (!gMasks) gMasks = [NSMutableDictionary dictionary];
    NSString *id_key = [NSString stringWithFormat:@"%@|%.2f|%.0f|%.2f|%.1f|%@", name, size, weight, inter, ech, s];
    YtMask *m = gMasks[id_key];
    if (m) { m->seen = gImage; return m; }
    if (!s.length) return nil;
    TIMER(1);
    NSFont *f = typeface(name, size, weight);
    CTLineRef l = CTLineCreateWithAttributedString((CFAttributedStringRef)assign(s, f, inter));
    m = [YtMask new];
    m->width = CTLineGetTypographicBounds(l, NULL, NULL, NULL);
    m->asc = ceilf(f.ascender);
    m->height = m->asc + ceilf(-f.descender);
    m->margin = 14;
    int w = (int)ceilf((m->width + 2 * m->margin) * ech), h = (int)ceilf((m->height + 2 * m->margin) * ech);
    w = MIN(w, 8192); h = MIN(h, 4096);
    m->wpt = w / ech; m->hpt = h / ech;
    size_t n = (size_t)w * h;
    uint8_t *g = calloc(n, 1), *px = malloc(n * 4);
    CGColorSpaceRef gray = CGColorSpaceCreateDeviceGray();
    CGContextRef c = CGBitmapContextCreate(g, w, h, 8, w, gray, (CGBitmapInfo)kCGImageAlphaNone);
    CGColorSpaceRelease(gray);
    CGContextSetGrayFillColor(c, 1, 1);
    CGContextSetShouldSmoothFonts(c, false);
    CGContextScaleCTM(c, ech, ech);
    CGContextSetTextPosition(c, m->margin, m->hpt - m->margin - m->asc);
    CTLineDraw(l, c);
    CGContextRelease(c);
    CFRelease(l);
    float *a = malloc(n * 4), *b = malloc(n * 4), *t = malloc(n * 4), *di = malloc(n * 4), *from = malloc(n * 4);
    for (size_t i = 0; i < n; i++) {
        a[i] = b[i] = g[i] / 255.f;
        float k = a[i];
        di[i] = k <= 0 ? 0 : k >= 1 ? 1e20f : k * k;       // distance to the outside
        from[i] = k >= 1 ? 0 : k <= 0 ? 1e20f : (1 - k) * (1 - k);
    }
    int r = (int)ceilf(3 * ech) + 1;
    float *line = malloc(w * 4);
    box_blur(a, t, line, w, h, (int)lroundf(0.9f * ech));
    box_blur(b, t, line, w, h, (int)lroundf(3.6f * ech));
    distance2(di, t, w, h, r);
    distance2(from, t, w, h, r);
    free(line);
    for (size_t i = 0; i < n; i++) {
        float sd = (sqrtf(di[i]) - sqrtf(from[i])) / ech;     // points, positive inside
        px[4 * i] = g[i];
        px[4 * i + 1] = (uint8_t)lroundf(fminf(a[i], 1) * 255);
        px[4 * i + 2] = (uint8_t)lroundf(fminf(b[i], 1) * 255);
        px[4 * i + 3] = (uint8_t)lroundf(fminf(fmaxf(0.5f + sd / 6.f, 0), 1) * 255);
    }
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:w height:h mipmapped:NO];
    d.usage = MTLTextureUsageShaderRead;
    m->tex = [gDev newTextureWithDescriptor:d];
    [m->tex replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:px bytesPerRow:w * 4];
    free(g); free(px); free(a); free(b); free(t); free(di); free(from);
    m->seen = gImage;
    gMasks[id_key] = m;
    return m;
}

static void purge_masks(void) {
    if (gMasks.count < 400) return;
    for (NSString *k in gMasks.allKeys) if (gImage - gMasks[k]->seen > 240) [gMasks removeObjectForKey:k];
}

// ---------------------------------------------------------------------------------------
// Rendering
// ---------------------------------------------------------------------------------------
@interface YtCanvas : NSObject {
  @public
    uint64_t host;
    NSData *numbers, *octets;
    NSMutableArray<id<MTLTexture>> *reserve;              // working textures, reused from frame to frame
    NSMutableArray<id<MTLTexture>> *outlets;
}
@end
@implementation YtCanvas
@end

static NSMutableDictionary<NSNumber *, YtCanvas *> *gCanvases;

typedef struct { float x, y, w, h; } R;
static R r_inter(R a, R b) {
    float x = fmaxf(a.x, b.x), y = fmaxf(a.y, b.y);
    return (R){x, y, fmaxf(0, fminf(a.x + a.w, b.x + b.w) - x), fmaxf(0, fminf(a.y + a.h, b.y + b.h) - y)};
}
static R r_union(R a, R b) {
    if (a.w <= 0 || a.h <= 0) return b;
    if (b.w <= 0 || b.h <= 0) return a;
    float x = fminf(a.x, b.x), y = fminf(a.y, b.y);
    return (R){x, y, fmaxf(a.x + a.w, b.x + b.w) - x, fmaxf(a.y + a.h, b.y + b.h) - y};
}
static R r_pixels(R r, float e) {
    float x = floorf(r.x * e) / e, y = floorf(r.y * e) / e;
    return (R){x, y, ceilf((r.x + r.w) * e) / e - x, ceilf((r.y + r.h) * e) / e - y};
}
static R transform_r(R r, const float *m) {
    float x0 = 1e9f, y0 = 1e9f, x1 = -1e9f, y1 = -1e9f;
    for (int i = 0; i < 4; i++) {
        float x = r.x + (i & 1) * r.w, y = r.y + (i >> 1) * r.h, X = m[0] * x + m[2] * y + m[4], Y = m[1] * x + m[3] * y + m[5];
        x0 = fminf(x0, X); y0 = fminf(y0, Y); x1 = fmaxf(x1, X); y1 = fmaxf(y1, Y);
    }
    return (R){x0, y0, x1 - x0, y1 - y0};
}

static id<MTLTexture> texture(YtCanvas *t, int w, int h) {
    w = (w + 63) & ~63; h = (h + 63) & ~63;
    for (NSUInteger i = 0; i < t->reserve.count; i++) {
        id<MTLTexture> x = t->reserve[i];
        if ((int)x.width == w && (int)x.height == h) {
            [t->reserve removeObjectAtIndex:i];
            [t->outlets addObject:x];
            return x;
        }
    }
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:w height:h mipmapped:NO];
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
    d.storageMode = MTLStorageModePrivate;
    id<MTLTexture> x = [gDev newTextureWithDescriptor:d];
    if (x) [t->outlets addObject:x];
    return x;
}

typedef struct { __unsafe_unretained id<MTLTexture> tex; R zone; } Level;
typedef struct {
    __unsafe_unretained YtCanvas *t;
    __unsafe_unretained id<MTLCommandBuffer> cb;
    __strong id<MTLRenderCommandEncoder> enc;
    Level stack[LEVELS];
    int n;
    float ech, globals[16], m[6];
    BOOL clip;
    R zrogne;
    BOOL framed;                                         // scene placed in `framing` (showcase)
    R framing;
    __strong id<MTLTexture> backgroundFrame;
} State;

static void begin_encoding(State *e, BOOL erase) {
    MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor renderPassDescriptor];
    d.colorAttachments[0].texture = e->stack[e->n].tex;
    d.colorAttachments[0].loadAction = erase ? MTLLoadActionClear : MTLLoadActionLoad;
    d.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0);
    d.colorAttachments[0].storeAction = MTLStoreActionStore;
    e->enc = [e->cb renderCommandEncoderWithDescriptor:d];
}
static void end_encoding(State *e) { [e->enc endEncoding]; e->enc = nil; }

static void copy(id<MTLBlitCommandEncoder> b, id<MTLTexture> src, R s, id<MTLTexture> dst, float ech) {
    NSUInteger x = lroundf(s.x * ech), y = lroundf(s.y * ech);
    if (x >= src.width || y >= src.height) return;
    NSUInteger w = MIN((NSUInteger)lroundf(s.w * ech), src.width - x), h = MIN((NSUInteger)lroundf(s.h * ech), src.height - y);
    if (!w || !h) return;
    [b copyFromTexture:src sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(x, y, 0) sourceSize:MTLSizeMake(w, h, 1) toTexture:dst destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)];
}

typedef struct { float pos[2], local[2], uvtex[2], uvbg[2]; } Vertex;
typedef struct { float rect[4], text[4], texpp[2], background_pp[2]; } Quad;

// Draws `r`; `ztex` = area (points) covered from the origin of `tex`.
static void quad(State *e, NSString *name, R r, const float *p, int np, id<MTLTexture> tex, R ztex, const float *text, BOOL readBackground) {
    if (r.w <= 0 || r.h <= 0) return;
    Level nv = e->stack[e->n];
    id<MTLTexture> background = nil;
    if (readBackground) {
        end_encoding(e);
        // Showcase: a single copy serves every scene, and only their frame is copied into it again.
        BOOL shared = e->framed && !e->n;
        background = shared && e->backgroundFrame ? e->backgroundFrame : texture(e->t, (int)nv.tex.width, (int)nv.tex.height);
        id<MTLBlitCommandEncoder> b = [e->cb blitCommandEncoder];
        if (shared) {
            e->backgroundFrame = background;
            R c = r_inter(e->framing, nv.zone);
            NSUInteger x = lroundf((c.x - nv.zone.x) * e->ech), y = lroundf((c.y - nv.zone.y) * e->ech);
            NSUInteger w = MIN((NSUInteger)lroundf(c.w * e->ech), nv.tex.width - MIN(x, nv.tex.width)), h = MIN((NSUInteger)lroundf(c.h * e->ech), nv.tex.height - MIN(y, nv.tex.height));
            if (w && h) [b copyFromTexture:nv.tex sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(x, y, 0) sourceSize:MTLSizeMake(w, h, 1) toTexture:background destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(x, y, 0)];
        } else [b copyFromTexture:nv.tex toTexture:background];
        [b endEncoding];
        begin_encoding(e, NO);
    }
    id<MTLRenderPipelineState> ps = tier(name) ?: tier(@"canvas_error");
    if (!ps) return;
    float W = nv.tex.width / e->ech, H = nv.tex.height / e->ech;
    float tw = tex ? tex.width / e->ech : 1, th = tex ? tex.height / e->ech : 1;
    // Inside a group, everything stays in the scene's coordinates; laying the group down places it.
    BOOL pose = e->framed && !e->n;
    float ox = pose ? e->framing.x : 0, oy = pose ? e->framing.y : 0;
    Vertex s[4];
    for (int i = 0; i < 4; i++) {
        float lx = (i & 1) * r.w, ly = (i >> 1) * r.h, x = r.x + lx, y = r.y + ly;
        float X = e->m[0] * x + e->m[2] * y + e->m[4] + ox, Y = e->m[1] * x + e->m[3] * y + e->m[5] + oy;
        s[i] = (Vertex){{(X - nv.zone.x) / W * 2 - 1, 1 - (Y - nv.zone.y) / H * 2}, {lx, ly}, {(x - ztex.x) / tw, (y - ztex.y) / th}, {(X - nv.zone.x) / W, (Y - nv.zone.y) / H}};
    }
    float size[2] = {r.w, r.h};
    Quad q = {{r.x, r.y, r.w, r.h}, {0}, {1 / tw, 1 / th}, {1 / W, 1 / H}};
    if (text) memcpy(q.text, text, 16);
    R z = nv.zone;
    if (pose) z = r_inter(z, e->framing);
    if (e->clip) z = r_inter(z, (R){e->zrogne.x + ox, e->zrogne.y + oy, e->zrogne.w, e->zrogne.h});
    NSUInteger sx = lroundf((z.x - nv.zone.x) * e->ech), sy = lroundf((z.y - nv.zone.y) * e->ech);
    NSUInteger sw = MIN((NSUInteger)lroundf(z.w * e->ech), nv.tex.width - MIN(sx, nv.tex.width)), sh = MIN((NSUInteger)lroundf(z.h * e->ech), nv.tex.height - MIN(sy, nv.tex.height));
    if (!sw || !sh) return;
    float params[MAX_PARAMS] = {0};
    memcpy(params, p, sizeof(float) * MIN(np, MAX_PARAMS));
    [e->enc setScissorRect:(MTLScissorRect){sx, sy, sw, sh}];
    [e->enc setRenderPipelineState:ps];
    [e->enc setVertexBytes:s length:sizeof s atIndex:0];
    [e->enc setVertexBytes:size length:sizeof size atIndex:1];
    [e->enc setFragmentBytes:params length:sizeof(float) * MAX(32, MIN(np, MAX_PARAMS)) atIndex:0];
    [e->enc setFragmentBytes:e->globals length:sizeof e->globals atIndex:1];
    [e->enc setFragmentBytes:&q length:sizeof q atIndex:2];
    static id<MTLTexture> empty;
    if (!empty) {
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:1 height:1 mipmapped:NO];
        uint32_t zero = 0;
        empty = [gDev newTextureWithDescriptor:d];
        [empty replaceRegion:MTLRegionMake2D(0, 0, 1, 1) mipmapLevel:0 withBytes:&zero bytesPerRow:4];
    }
    [e->enc setFragmentTexture:tex ?: empty atIndex:0];
    [e->enc setFragmentTexture:background ?: empty atIndex:1];
    [e->enc drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
}

// Operations: [op, total length, …]. A string = (start, length) in the bytes.
//   GLOBALS    16 floats
//   LAYER      name(2) x y w h  reads_background  params…
//   TEXT       name(2) font(2) text(2) x y size weight letter_spacing align  params…
//              (y = baseline)
//   INTERFACE  name(2) x y w h  params…
//   GROUP      x y w h
//   GROUP_END  name(2)  params…
//   TRANSFORM  a b c d tx ty          CLIP active x y w h
//   FRAME      active x y w h         what follows is a w × h scene placed at x, y
#define CH(i) to_string(oc + (size_t)f[i], (size_t)f[(i) + 1])
#define CH_OK(i) (f[i] >= 0 && f[(i) + 1] >= 0 && (size_t)f[i] + (size_t)f[(i) + 1] <= noc)

static R zone_op(const float *f, int op, float ech, const uint8_t *oc) {
    if (op == OP_LAYER) return (R){f[4], f[5], f[6], f[7]};
    if (op == OP_INTERFACE) return (R){f[4], f[5], f[6], f[7]};
    if (op == OP_GROUP) return (R){f[2], f[3], f[4], f[5]};
    YtMask *m = mask(CH(4), f[10], f[11], f[12], CH(6), ech);
    if (!m) return (R){0};
    float x = f[8] - m->margin, y = f[9] - m->asc - m->margin;
    if (f[13] > 0) { x = roundf(x * ech) / ech; y = roundf(y * ech) / ech; }
    return (R){x, y, m->wpt, m->hpt};
}

// YADA_GPU=1: GPU time of each frame, Blood's pass included, with the phase and age.
static void measure_gpu(id<MTLCommandBuffer> cb, const float *globals) {
    static int is_active = -1;
    if (is_active < 0) is_active = getenv("YADA_GPU") != NULL;
    if (!is_active) return;
    int phase = globals[6];
    float age = globals[7];
    [cb addCompletedHandler:^(id<MTLCommandBuffer> c) { fprintf(stderr, "gpu %.2f ms · phase %d at %.3f s\n", (c.GPUEndTime - c.GPUStartTime) * 1e3, phase, age); }];
}

static void give_back(void *ctx, void *dev, void *cbuf, void *target, uint32_t wpt, uint32_t hpt, float ech) {
    @autoreleasepool {
        YtCanvas *t = (__bridge YtCanvas *)ctx;
        if (!t->numbers.length) return;
        gDev = (__bridge id<MTLDevice>)dev;
        prepare();
        gImage++;
        id<MTLCommandBuffer> cb = (__bridge id<MTLCommandBuffer>)cbuf;
        measure_gpu(cb, (const float *)t->numbers.bytes + 2);
        yt_smoothness_rendered(cb, 0);
        id<MTLTexture> but = (__bridge id<MTLTexture>)target;
        const float *base = t->numbers.bytes, *end = base + t->numbers.length / 4;
        const uint8_t *oc = t->octets.bytes;
        size_t noc = t->octets.length;
        static const float ident[6] = {1, 0, 0, 1, 0, 0};

        // 1. Useful area: the union of everything drawn, to keep textures as small as possible.
        R zone = {0}, zi = {0}, screen = {0, 0, wpt, hpt};
        float m[6];
        memcpy(m, ident, sizeof m);
        int prof = 0;
        R framing = screen;
        for (const float *f = base; f + 1 < end; f += (int)f[1]) {
            int op = (int)f[0], lg = (int)f[1];
            if (lg < 2 || f + lg > end) { error(@"invalid operation list"); return; }
            if (op == OP_TRANSFORM) memcpy(m, f + 2, sizeof m);
            if (op == OP_FRAME) { framing = f[2] > 0 ? (R){f[3], f[4], f[5], f[6]} : screen; memcpy(m, ident, sizeof m); }
            if ((op == OP_LAYER || op == OP_TEXT || op == OP_INTERFACE) && !CH_OK(2)) { error(@"string out of bounds"); return; }
            if (op == OP_TEXT && (!CH_OK(4) || !CH_OK(6))) { error(@"string out of bounds"); return; }
            if (op == OP_LAYER || op == OP_TEXT || op == OP_INTERFACE || op == OP_GROUP) {
                R r = zone_op(f, op, ech, oc);
                if (op == OP_INTERFACE) zi = r_union(zi, r_inter(r_pixels(r, ech), screen));
                if (prof == 0 && r.w > 0) {
                    R q = transform_r(r, m);
                    zone = r_union(zone, r_inter(r_inter((R){q.x + framing.x, q.y + framing.y, q.w, q.h}, framing), screen));
                }
                if (op == OP_GROUP) prof++;
            }
            if (op == OP_GROUP_END && prof > 0) prof--;
        }
        zone = r_inter(r_pixels(zone, ech), screen);
        if (zone.w <= 0 || zone.h <= 0) return;

        // 2. Copy of the Blood interface, if the theme places it in the stack itself.
        id<MTLTexture> butU = but.pixelFormat == MTLPixelFormatBGRA8Unorm ? but : [but newTextureViewWithPixelFormat:MTLPixelFormatBGRA8Unorm];
        id<MTLTexture> ui = nil;
        BOOL replaces = zi.w > 0;
        if (replaces) {
            zone = r_union(zone, zi);
            ui = texture(t, lroundf(zi.w * ech), lroundf(zi.h * ech));
            id<MTLBlitCommandEncoder> b = [cb blitCommandEncoder];
            copy(b, butU, zi, ui, ech);
            [b endEncoding];
        }

        // 3. Replay.
        State e = {.t = t, .cb = cb, .ech = ech};
        memcpy(e.m, ident, sizeof e.m);
        e.stack[0] = (Level){texture(t, lroundf(zone.w * ech), lroundf(zone.h * ech)), zone};
        begin_encoding(&e, YES);
        for (const float *f = base; f + 1 < end; f += (int)f[1]) {
            int op = (int)f[0], lg = (int)f[1];
            switch (op) {
            case OP_GLOBALS:
                memcpy(e.globals, f + 2, sizeof(float) * MIN(16, lg - 2));
                e.globals[0] = wpt; e.globals[1] = hpt; e.globals[2] = ech;
                break;
            case OP_LAYER:
                quad(&e, CH(2), (R){f[4], f[5], f[6], f[7]}, f + 9, lg - 9, nil, (R){0}, NULL, f[8] > 0);
                break;
            case OP_TEXT: {
                YtMask *k = mask(CH(4), f[10], f[11], f[12], CH(6), ech);
                if (!k) break;
                R r = zone_op(f, op, ech, oc);
                float tx[4] = {k->width, k->height, k->asc, k->margin};
                quad(&e, CH(2), r, f + 14, lg - 14, k->tex, r, tx, NO);
                break;
            }
            case OP_INTERFACE:
                quad(&e, CH(2), (R){f[4], f[5], f[6], f[7]}, f + 8, lg - 8, ui, zi, NULL, NO);
                break;
            case OP_GROUP: {
                if (e.n + 1 >= LEVELS) { error(@"groups nested too deep (4 at most)"); break; }
                end_encoding(&e);
                R z = r_pixels((R){f[2], f[3], fmaxf(f[4], 1), fmaxf(f[5], 1)}, ech);
                z.w = fminf(z.w, 8192 / ech); z.h = fminf(z.h, 8192 / ech);
                e.stack[++e.n] = (Level){texture(t, lroundf(z.w * ech), lroundf(z.h * ech)), z};
                begin_encoding(&e, YES);
                break;
            }
            case OP_GROUP_END: {
                if (!e.n) break;
                Level g = e.stack[e.n];
                end_encoding(&e);
                e.n--;
                begin_encoding(&e, NO);
                quad(&e, CH(2), g.zone, f + 4, lg - 4, g.tex, g.zone, NULL, NO);
                break;
            }
            case OP_TRANSFORM: memcpy(e.m, f + 2, sizeof e.m); break;
            case OP_FRAME:
                e.framed = f[2] > 0;
                e.framing = (R){f[3], f[4], f[5], f[6]};
                memcpy(e.m, ident, sizeof e.m);
                e.clip = NO;
                break;
            case OP_CLIP: e.clip = f[2] > 0; e.zrogne = (R){f[3], f[4], f[5], f[6]}; break;
            default: break;
            }
        }
        while (e.n) { end_encoding(&e); e.n--; begin_encoding(&e, NO); }
        end_encoding(&e);

        // 4. Into Blood's image: an exact copy if the interface is in the stack (or if the target is
        //    empty there); otherwise the result is laid on top.
        id<MTLRenderPipelineState> ps = tier(@"canvas_copy");
        if (replaces) {
            id<MTLBlitCommandEncoder> b = [cb blitCommandEncoder];
            [b copyFromTexture:e.stack[0].tex sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
                    sourceSize:MTLSizeMake(MIN((NSUInteger)lroundf(zone.w * ech), but.width - lroundf(zone.x * ech)), MIN((NSUInteger)lroundf(zone.h * ech), but.height - lroundf(zone.y * ech)), 1)
                     toTexture:butU destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(lroundf(zone.x * ech), lroundf(zone.y * ech), 0)];
            [b endEncoding];
        } else if (ps) {
            e.n = 0;
            id<MTLTexture> scene = e.stack[0].tex;
            e.stack[0] = (Level){butU, screen};
            memcpy(e.m, ident, sizeof e.m);
            e.clip = e.framed = NO;
            begin_encoding(&e, NO);
            float one = 1;
            quad(&e, @"canvas_copy", zone, &one, 1, scene, zone, NULL, NO);
            end_encoding(&e);
        }

        // 5. The textures go back to the reserve; only this frame's are kept.
        [t->reserve setArray:t->outlets];
        [t->outlets removeAllObjects];
        purge_masks();
        yt_smoothness_rendered(cb, 1);
    }
}

// ---------------------------------------------------------------------------------------
// Calls from Blood
// ---------------------------------------------------------------------------------------
void yt_submit(uint64_t host, const float *f, size_t nf, const uint8_t *oc, size_t noc) {
    @autoreleasepool {
        if (!gCanvases) gCanvases = [NSMutableDictionary dictionary];
        YtCanvas *t = gCanvases[@(host)];
        if (!t) {
            t = [YtCanvas new];
            t->host = host;
            t->reserve = [NSMutableArray array];
            t->outlets = [NSMutableArray array];
            gCanvases[@(host)] = t;
            blood_mac_set_post_pass(host, give_back, (__bridge void *)t);
        }
        t->numbers = [NSData dataWithBytes:f length:nf * 4];
        t->octets = [NSData dataWithBytes:oc length:noc];
        if (!nf) [t->reserve removeAllObjects];            // window at rest: nothing kept in memory
    }
}

// Computes the masks for this list's texts ahead of time, drawing nothing. A font's first letter,
// and above all a sign it lacks ("↵"), costs CoreText 10 to 17 ms.
void yt_prewarm(uint64_t host, const float *base, size_t nf, const uint8_t *oc, size_t noc) {
    @autoreleasepool {
        if (!gDev) gDev = MTLCreateSystemDefaultDevice();
        NSWindow *w = (__bridge NSWindow *)blood_mac_nswindow(host);
        float ech = w ? w.backingScaleFactor : 2;
        const float *end = base + nf;
        for (const float *f = base; f + 1 < end; f += (int)f[1]) {
            int lg = (int)f[1];
            if (lg < 2 || f + lg > end) return;
            if ((int)f[0] == OP_TEXT && CH_OK(4) && CH_OK(6)) mask(CH(4), f[10], f[11], f[12], CH(6), ech);
        }
    }
}

void yt_detach(uint64_t host) {
    if (!gCanvases[@(host)]) return;
    blood_mac_set_post_pass(host, NULL, NULL);
    [gCanvases removeObjectForKey:@(host)];
}

uint32_t yt_errors(void) { return gErrors; }

size_t yt_last_error(uint8_t *o, size_t no) {
    const char *s = gLastError.UTF8String;
    size_t n = MIN(strlen(s), no);
    memcpy(o, s, n);
    return n;
}

// Recompiles shaders whose file has changed (development). Returns 1 if anything changed.
uint32_t yt_reload(void) {
    @autoreleasepool {
        uint32_t r = 0;
        for (NSString *batch in gDates.allKeys) {
            if (batch_date(batch) <= gDates[batch].doubleValue) continue;
            r = 1;
            if ([batch isEqualToString:@"canvas"]) { [gLibraries removeAllObjects]; [gPipes removeAllObjects]; [gDates removeAllObjects]; break; }
            [gLibraries removeObjectForKey:batch];
            [gDates removeObjectForKey:batch];
            for (NSString *k in gPipes.allKeys) if ([k hasPrefix:[batch stringByAppendingString:@"."]]) [gPipes removeObjectForKey:k];
        }
        if (r) yp_log_c("canvas: shaders reloaded");
        return r;
    }
}
