// Renders Yada's app icon (Gallium: anodized dark plate + liquid mirror metal drop) to a PNG.
// Usage: app-icon <size_px> <output.png>
// Material math matches src/themes/gallium/gallium.metal.
#import <AppKit/AppKit.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

static inline float clampf(float x, float a, float b) { return x < a ? a : (x > b ? b : x); }
static inline float satf(float x) { return clampf(x, 0.0f, 1.0f); }
static inline float mixf(float a, float b, float t) { return a + (b - a) * t; }
static inline float smoothstepf(float e0, float e1, float x) {
    float t = satf((x - e0) / (e1 - e0));
    return t * t * (3.0f - 2.0f * t);
}
static inline float gaussf(float x) { return expf(-x * x); }

typedef struct { float r, g, b; } rgb;
static inline rgb rgb_mix(rgb a, rgb b, float t) { return (rgb){mixf(a.r, b.r, t), mixf(a.g, b.g, t), mixf(a.b, b.b, t)}; }
static inline rgb rgb_add(rgb a, rgb b) { return (rgb){a.r + b.r, a.g + b.g, a.b + b.b}; }
static inline rgb rgb_scale(rgb a, float s) { return (rgb){a.r * s, a.g * s, a.b * s}; }

// Virtual studio reflection from gallium.metal (`mirror`).
static rgb mirror_env(float vx, float vy, float vz) {
    float x = vx;
    float y = vy + 0.33f * x + 0.18f * sinf(4.5f * x + 1.6f * vz);
    float s_sky = smoothstepf(-0.88f, 0.0f, y);
    rgb sky = {0.90f - 0.64f * s_sky, 0.94f - 0.64f * s_sky, 1.0f - 0.64f * s_sky};
    rgb gnd = rgb_mix((rgb){0.028f, 0.04f, 0.075f}, (rgb){0.85f, 0.89f, 0.95f}, smoothstepf(0.12f, 0.68f, y));
    rgb c = rgb_mix(sky, gnd, smoothstepf(-0.022f, 0.023f, y));
    c = rgb_mix(c, (rgb){1.0f, 1.0f, 1.0f}, smoothstepf(-0.5f, -0.43f, y) * (1.0f - smoothstepf(-0.18f, -0.158f, y)));
    c = rgb_mix(c, (rgb){0.036f, 0.045f, 0.064f}, smoothstepf(0.70f, 0.86f, y));
    c = rgb_add(c, rgb_scale((rgb){0.8f, 0.9f, 1.0f}, gaussf((y - 0.37f) * 23.0f)));
    c = rgb_add(c, rgb_scale((rgb){1.0f, 0.78f, 0.56f}, gaussf((x + 0.79f + 0.14f * vy) * 8.0f) * 0.82f));
    c = rgb_add(c, rgb_scale((rgb){0.45f, 0.75f, 1.0f}, gaussf((x - 0.81f - 0.21f * vy) * 15.0f)));
    float s_dark = smoothstepf(0.28f, 0.34f, vz - 0.8f * x) * (1.0f - smoothstepf(0.45f, 0.53f, vz - 0.8f * x)) * 0.84f;
    c = rgb_mix(c, (rgb){0.015f, 0.023f, 0.045f}, s_dark);
    c = rgb_mix(c, (rgb){0.25f, 0.22f, 0.54f}, 0.35f * gaussf((y - 0.85f) * 4.0f));
    return (rgb){satf(c.r), satf(c.g), satf(c.b)};
}

// macOS icon squircle SDF (continuous superellipse corners).
static float squircle_sdf(float px, float py, float hs, float rad) {
    const float n = 4.5f;
    float qx = fmaxf(fabsf(px) - (hs - rad), 0.0f);
    float qy = fmaxf(fabsf(py) - (hs - rad), 0.0f);
    return powf(powf(qx, n) + powf(qy, n), 1.0f / n) - rad;
}

static float metal_grain(float x, float y) {
    float qx = x * 0.103f; qx -= floorf(qx);
    float qy = y * 0.108f; qy -= floorf(qy);
    float d = qx * (qy + 19.19f) + qy * (qx + 19.19f);
    qx += d; qy += d;
    float v = (qx + qy) * qy;
    return (v - floorf(v)) - 0.5f;
}

static void sample_pixel(float px, float py, float W, float *out_r, float *out_g, float *out_b, float *out_a) {
    // macOS HIG grid: 824x824 icon inside 1024x1024 canvas.
    float hs = W * (412.0f / 1024.0f);
    float rad = W * (186.0f / 1024.0f);
    float cx = W * 0.5f, cy = W * 0.5f;
    float dx = px - cx, dy = py - cy;
    float aa = 0.75f;

    float sd = squircle_sdf(dx, dy, hs, rad);
    // Soft macOS ambient/drop shadow under the squircle.
    float sd_sh = squircle_sdf(dx, dy - W * (14.0f / 1024.0f), hs * 0.992f, rad);
    float sh_a = 0.30f * gaussf(fmaxf(0.0f, sd_sh) / (W * (32.0f / 1024.0f))) * smoothstepf(-aa, aa * 2.0f, sd);
    if (sd > aa) {
        *out_r = 0.015f; *out_g = 0.020f; *out_b = 0.035f; *out_a = sh_a;
        return;
    }

    float cov = 1.0f - smoothstepf(-aa, aa, sd);
    float depth = -sd;
    float fx = clampf(dx / hs, -1.0f, 1.0f);
    float fy = clampf(dy / hs, -1.0f, 1.0f);

    // Anodized dark Gallium satin plate.
    float moire = sinf(fx * 2.4f + 0.7f + 0.8f * fy);
    float moire2 = sinf(fx * 5.3f - 1.1f);
    float top = smoothstepf(-1.2f, 1.0f, fy);
    float g_warm = gaussf((fx + 0.95f) * 7.0f);
    float g_cool = gaussf((fx - 0.95f) * 7.0f);
    float grain = metal_grain(px, py) * 0.008f;

    rgb base = rgb_mix((rgb){0.215f, 0.222f, 0.240f}, (rgb){0.105f, 0.112f, 0.128f}, top);
    float mod = 1.0f - 0.04f * moire - 0.02f * moire2;
    float sheen = 0.045f * gaussf((fx * 0.8f - fy * 0.35f + 0.25f) * 1.6f);
    rgb plate = {
        base.r * mod + 0.03f * (g_warm + 0.55f * g_cool) + sheen + grain,
        base.g * mod + 0.03f * (0.80f * g_warm + 0.78f * g_cool) + sheen + grain,
        base.b * mod + 0.03f * (0.60f * g_warm + g_cool) + sheen + grain,
    };

    // Metallic rim bevel and subtle ridge highlight.
    float rim_w = W * 0.036f;
    float rim = 1.0f - smoothstepf(0.0f, rim_w, depth);
    float ridge = gaussf((depth - W * 0.011f) / (W * 0.013f)) * 0.38f;
    float edge_dark = 1.0f - smoothstepf(0.0f, W * 0.008f, depth);
    plate = rgb_mix(plate, (rgb){0.55f, 0.59f, 0.66f}, rim * 0.45f);
    plate = rgb_mix(plate, (rgb){0.95f, 0.97f, 1.0f}, ridge * (0.72f - 0.30f * fy));
    plate = rgb_mix(plate, (rgb){0.06f, 0.08f, 0.12f}, 0.75f * edge_dark);

    // Liquid mirror Gallium drop (from gallium.metal).
    float bx = hs * 0.57f, by = hs * 0.52f;
    float ux = dx / bx, uy = dy / by;
    float len = hypotf(ux, uy);
    float dir_x = ux / fmaxf(len, 0.72f), dir_y = uy / fmaxf(len, 0.72f);
    float t = 0.72f;
    float billow = sinf(4.3f * dir_x + 1.6f * dir_y + t * 4.0f) + 0.54f * cosf(5.1f * dir_y - 3.1f * dir_x - t * 5.0f);
    float def = 0.052f * billow;
    float dd = (len - 1.0f + def) * fminf(bx, by);

    // Drop shadow cast onto the anodized plate.
    float s_len = hypotf(dx / (bx * 1.03f), (dy - W * 0.034f) / (by * 1.03f));
    float ds = (s_len - 1.0f + def * 0.6f) * fminf(bx, by);
    float drop_sh = dd > 0.0f ? 0.50f * gaussf(fmaxf(0.0f, ds) / (W * 0.068f)) : 0.0f;
    plate.r *= (1.0f - drop_sh * 0.74f);
    plate.g *= (1.0f - drop_sh * 0.74f);
    plate.b *= (1.0f - drop_sh * 0.72f);

    if (dd < aa) {
        float drop_a = 1.0f - smoothstepf(-aa, aa, dd);
        float denom = fmaxf(0.56f, 1.0f - def);
        float rx = ux / denom, ry = uy / denom;
        float r2 = fminf(0.999f, rx * rx + ry * ry);
        float zeta = sqrtf(fmaxf(0.001f, 1.0f - r2));
        float wx = cosf(3.2f * ux + 1.6f * uy + 3.0f * t);
        float wy = sinf(3.6f * ux - 4.1f * uy + 3.3f * t);
        float nx = rx + wx * 0.28f * zeta;
        float ny = ry + wy * 0.28f * zeta;
        float nz = zeta;
        float nl = sqrtf(nx * nx + ny * ny + nz * nz);
        nx /= nl; ny /= nl; nz /= nl;
        rgb env = mirror_env(2.0f * nx * nz, 2.0f * ny * nz, 2.0f * nz * nz - 1.0f);
        float rim_d = 1.0f - smoothstepf(0.0f, W * 0.011f, -dd);
        float spec = gaussf((-dd - W * 0.010f) / (W * 0.013f)) * 0.45f;
        rgb drop = rgb_mix(env, (rgb){0.96f, 0.98f, 1.0f}, spec);
        drop = rgb_mix(drop, (rgb){0.07f, 0.09f, 0.13f}, 0.72f * rim_d);
        plate = rgb_mix(plate, drop, drop_a);
    }

    // Composite plate over outer drop shadow at edge AA pixels.
    float out_alpha = cov + sh_a * (1.0f - cov);
    if (out_alpha > 0.0f) {
        *out_r = satf((plate.r * cov + 0.015f * sh_a * (1.0f - cov)) / out_alpha);
        *out_g = satf((plate.g * cov + 0.020f * sh_a * (1.0f - cov)) / out_alpha);
        *out_b = satf((plate.b * cov + 0.035f * sh_a * (1.0f - cov)) / out_alpha);
    } else {
        *out_r = *out_g = *out_b = 0.0f;
    }
    *out_a = satf(out_alpha);
}

int main(int argc, char **argv) {
    if (argc < 3) {
        fprintf(stderr, "usage: %s <size_px> <output.png>\n", argv[0]);
        return 2;
    }
    int size = atoi(argv[1]);
    if (size < 16 || size > 2048) {
        fprintf(stderr, "size out of range: %d\n", size);
        return 2;
    }
    @autoreleasepool {
        NSBitmapImageRep *rep = [[NSBitmapImageRep alloc]
            initWithBitmapDataPlanes:NULL
                          pixelsWide:size
                          pixelsHigh:size
                       bitsPerSample:8
                     samplesPerPixel:4
                            hasAlpha:YES
                            isPlanar:NO
                      colorSpaceName:NSCalibratedRGBColorSpace
                         bytesPerRow:size * 4
                        bitsPerPixel:32];
        unsigned char *buf = rep.bitmapData;
        // 2x2 supersampling for crisp edges at every icon resolution.
        const float offs[2] = {0.25f, 0.75f};
        for (int y = 0; y < size; y++) {
            for (int x = 0; x < size; x++) {
                float pr = 0, pg = 0, pb = 0, pa = 0;
                for (int sy = 0; sy < 2; sy++) {
                    for (int sx = 0; sx < 2; sx++) {
                        float r, g, b, a;
                        sample_pixel(x + offs[sx], y + offs[sy], (float)size, &r, &g, &b, &a);
                        pr += r * a; pg += g * a; pb += b * a; pa += a;
                    }
                }
                pa *= 0.25f;
                unsigned char *p = buf + (y * size + x) * 4;
                // NSBitmapImageRep uses premultiplied alpha.
                p[0] = (unsigned char)lroundf(satf(pr * 0.25f) * 255.0f);
                p[1] = (unsigned char)lroundf(satf(pg * 0.25f) * 255.0f);
                p[2] = (unsigned char)lroundf(satf(pb * 0.25f) * 255.0f);
                p[3] = (unsigned char)lroundf(satf(pa) * 255.0f);
            }
        }
        NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        NSString *out = @(argv[2]);
        if (![png writeToFile:out atomically:YES]) {
            fprintf(stderr, "failed to write %s\n", argv[2]);
            return 1;
        }
    }
    return 0;
}
