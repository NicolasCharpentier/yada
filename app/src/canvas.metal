// Prelude shared by all theme shaders. It is placed in front of the src/themes/<theme>/*.metal files,
// so they have nothing to include.
//
// A theme shader:
//   CANVAS(panel) {                        // called by t.layer("mytheme.panel", …)
//       float2 c = in.pos - in.size * 0.5;     // points, origin at the top left of the rectangle
//       float d = round_rect(c, in.size * 0.5 - 20.0, 16.0);
//       float a = edge(d, g);
//       return color(float3(p[0], p[1], p[2]), a);
//   }
// Parameters: p[i] (the floats passed by the theme), g (globals), q (geometry), tex, background.
// All colors are encoded sRGB (as in a color picker); the output is PREMULTIPLIED by alpha
// (simplest way: end with `color(rgb, a)`).
#include <metal_stdlib>
using namespace metal;

struct CanvasIn {
    float4 position [[position]];
    float2 pos;                    // current point, in points, in the rectangle's space
    float2 uv;                     // 0..1 over the rectangle
    float2 uvtex;                  // coordinate of this point in `tex`
    float2 uvbg;                 // coordinate of this point in `background`
    float2 size [[flat]];        // size of the rectangle, in points
};

struct CanvasGlobal {
    float2 window;                // window size, points
    float  scale;                // pixels per point
    float  time;                  // seconds since the overlay appeared
    float  level;                 // smoothed mic level 0..1
    float  dark;                 // 0 light, 1 dark (continuous during a switch)
    float  phase;                  // Phase number (core/contracts.blood)
    float  age;                    // seconds in the current phase
    float  opening;              // 0 listening … 1 panel open
    float  editing;                // 0 … 1 row of actions
    float  sending;                  // 0 … 1 progress of the sending gesture
    float  finalizing;           // 0 … 1
    float2 target;                  // target caret, points (-1,-1 if there is none)
    float2 unbound;
};

struct CanvasQuad {
    float4 rect;                   // x, y, w, h in the window, points
    float4 text;                  // text: width, line height, ascent, margin around it
    float2 texPerPt;               // texture step for 1 point (to offset a read of `tex`)
    float2 backgroundPerPt;              // same for `background`
};

constexpr sampler lin(filter::linear, address::clamp_to_edge);
constexpr sampler linzero(filter::linear, address::clamp_to_zero);

#define CANVAS(name) fragment float4 name(CanvasIn in [[stage_in]], \
    constant float *p [[buffer(0)]], constant CanvasGlobal &g [[buffer(1)]], constant CanvasQuad &q [[buffer(2)]], \
    texture2d<float> tex [[texture(0)]], texture2d<float> background [[texture(1)]])

// ---- Vertices (engine only) ------------------------------------------------------------
struct CanvasVertex { float2 pos_ndc; float2 local; float2 uvtex; float2 uvbg; };
struct CanvasSize { float2 size; };
vertex CanvasIn canvas_vertex(uint i [[vertex_id]], constant CanvasVertex *s [[buffer(0)]], constant CanvasSize &t [[buffer(1)]]) {
    CanvasIn o;
    o.position = float4(s[i].pos_ndc, 0, 1);
    o.pos = s[i].local; o.uv = s[i].local / max(t.size, float2(1e-4));
    o.uvtex = s[i].uvtex; o.uvbg = s[i].uvbg; o.size = t.size;
    return o;
}

// ---- Toolbox ---------------------------------------------------------------------------
static inline float4 color(float3 rgb, float a) { return float4(rgb * a, a); }
// Puts `above` over `below` (both premultiplied).
static inline float4 on(float4 above, float4 below) { return above + below * (1.0 - above.a); }
// Distance (points, negative inside) → antialiased coverage of a pixel.
static inline float edge(float d, constant CanvasGlobal &g) { return saturate(0.5 - d * g.scale); }
static inline float round_rect(float2 p, float2 half_size, float r) {
    r = min(r, min(half_size.x, half_size.y));
    float2 d = abs(p) - half_size + r;
    return length(max(d, 0.0)) + min(max(d.x, d.y), 0.0) - r;
}
// "Continuous" macOS-style corner (superellipse): n = 4..5.
static inline float continuous_rect(float2 p, float2 half_size, float r, float n) {
    r = min(r, min(half_size.x, half_size.y));
    float2 d = max(abs(p) - half_size + r, 0.0);
    float2 e = abs(p) - half_size;
    return pow(pow(d.x, n) + pow(d.y, n), 1.0 / n) + min(max(e.x, e.y) + r, 0.0) - r;
}
// Smooth union of two distances: k = blending radius (drops, metaballs).
static inline float merge(float a, float b, float k) {
    float h = max(k - abs(a - b), 0.0) / k;
    return min(a, b) - h * h * k * 0.25;
}
static inline float2 rotate(float2 p, float a) { float c = cos(a), s = sin(a); return float2(c * p.x - s * p.y, s * p.x + c * p.y); }
static inline float3 to_linear(float3 c) { return select(pow((c + 0.055) / 1.055, 2.4), c / 12.92, c <= 0.04045); }
static inline float3 to_srgb(float3 c) { c = max(c, 0.0); return select(1.055 * pow(c, 1.0 / 2.4) - 0.055, c * 12.92, c <= 0.0031308); }
static inline float random_value(float2 p) { float3 q = fract(float3(p.xyx) * 0.1031); q += dot(q, q.yzx + 33.33); return fract((q.x + q.y) * q.z); }
static inline float noise(float2 p) {
    float2 i = floor(p), f = fract(p), u = f * f * (3.0 - 2.0 * f);
    return mix(mix(random_value(i), random_value(i + float2(1, 0)), u.x), mix(random_value(i + float2(0, 1)), random_value(i + float2(1, 1)), u.x), u.y);
}
static inline float fractal_noise(float2 p, int octaves) {
    float s = 0, a = 0.5;
    for (int i = 0; i < octaves; i++) { s += a * noise(p); p = float2x2(1.6, 1.2, -1.2, 1.6) * p; a *= 0.5; }
    return s;
}
// Add to a slow gradient to break up banding (±½ level).
static inline float grain(float2 pixel) { return (random_value(pixel) - 0.5) / 255.0; }

// Reads a text mask (tex.r coverage, .g fine 1 pt blur, .b wide 4 pt blur,
// .a signed distance: 0.5 on the outline, larger inside, 1 = 3 pt inside).
static inline float4 text_at(CanvasIn in, constant CanvasQuad &q, texture2d<float> tex, float2 offset) {
    return tex.sample(linzero, in.uvtex - offset * q.texPerPt);
}

// ---- Built-in shaders ------------------------------------------------------------------
// Text: vertical gradient, two shadows, left-to-right reveal.
CANVAS(canvas_text) {
    float4 m = tex.sample(linzero, in.uvtex);
    float2 lp = in.pos - q.text.w;                       // the line's space
    float k = saturate(lp.y / max(q.text.y, 1.0));
    float4 ink = mix(float4(p[0], p[1], p[2], p[3]), float4(p[4], p[5], p[6], p[7]), k);
    float4 r = color(ink.rgb, ink.a * m.r);
    for (int i = 0; i < 2; i++) {
        constant float *o = p + 8 + i * 8;
        if (o[3] <= 0.0) continue;
        float4 mo = text_at(in, q, tex, float2(o[4], o[5]));
        float c = o[6] <= 1.0 ? mix(mo.r, mo.g, saturate(o[6])) : mix(mo.g, mo.b, saturate((o[6] - 1.0) / 3.0));
        r = on(r, color(float3(o[0], o[1], o[2]), o[3] * c));
    }
    float front = p[24] * (q.text.x + 10.0) - 5.0;       // chisel: soft edge of 10 points
    float rev = p[24] >= 1.0 ? 1.0 : saturate((front - lp.x) / 10.0 + 0.5);
    return r * rev * p[25];
}
// Rounded flat fill: top color, bottom color, border.
CANVAS(canvas_flat) {
    float d = round_rect(in.pos - in.size * 0.5, in.size * 0.5, p[8]);
    float4 c = mix(float4(p[0], p[1], p[2], p[3]), float4(p[4], p[5], p[6], p[7]), in.uv.y);
    float4 r = color(c.rgb, c.a);
    if (p[9] > 0.0) r = on(color(float3(p[10], p[11], p[12]), p[13] * edge(-d - p[9], g)), r);
    return r * edge(d, g);
}
// Soft drop shadow of a rounded rectangle (distance approximation).
CANVAS(canvas_shadow) {
    float2 half_size = in.size * 0.5 - p[5];
    float d = round_rect(in.pos - in.size * 0.5, half_size, p[4]);
    float a = 1.0 - smoothstep(-p[5], p[5], d);
    return color(float3(p[0], p[1], p[2]), p[3] * a * a);
}
// Copy of a group or of Blood's interface, with opacity.
CANVAS(canvas_copy) { return tex.sample(linzero, in.uvtex) * p[0]; }
// Blood's interface layer: sRGB bytes, alpha applied in linear → encoded premultiplied.
CANVAS(canvas_interface) {
    float4 b = tex.sample(linzero, in.uvtex);
    if (b.a <= 0.0) return float4(0);
    return color(to_srgb(saturate(to_linear(b.rgb) / b.a)), b.a) * p[0];
}
// Missing or broken shader: magenta checkerboard, so that it gets noticed.
CANVAS(canvas_error) { float k = fmod(floor(in.pos.x / 8) + floor(in.pos.y / 8), 2.0); return color(float3(1, 0, k), 0.8); }

// Make-believe mouse pointer, for the films. The tip is at (4, 3) in a 22 x 30 box.
CANVAS(canvas_pointer) {
    const float2 v[7] = {float2(4, 3), float2(4, 21), float2(8.2, 17.2), float2(11, 23.5), float2(13.9, 22.2), float2(11.1, 16.1), float2(16.7, 16.1)};
    float2 m = in.uv * float2(22, 30);
    float d = dot(m - v[0], m - v[0]), s = 1.0;
    for (int i = 0, j = 6; i < 7; j = i, i++) {
        float2 e = v[j] - v[i], w = m - v[i], b = w - e * saturate(dot(w, e) / dot(e, e));
        d = min(d, dot(b, b));
        bool3 c = bool3(m.y >= v[i].y, m.y < v[j].y, e.x * w.y > e.y * w.x);
        if (all(c) || !any(c)) s = -s;
    }
    d = s * sqrt(d);
    float shadow = 0.35 * saturate(1.0 - d / 5.0);
    return on(color(mix(float3(1.0), float3(0.06), edge(d + 0.6, g)), edge(d - 1.1, g)), color(float3(0.0), shadow)) * p[0];
}

// Backdrop of the captures: a fake desktop, with a text field under the flight's target.
CANVAS(canvas_backdrop) {
    float2 P = in.pos;
    float3 a = mix(float3(0.80, 0.84, 0.90), float3(0.10, 0.11, 0.16), g.dark), b = mix(float3(0.93, 0.88, 0.84), float3(0.20, 0.15, 0.22), g.dark);
    float3 c = mix(a, b, saturate(in.uv.y * 0.7 + in.uv.x * 0.5 + 0.15 * sin(in.uv.x * 5.0 + in.uv.y * 3.0)));
    float2 half_size = float2(in.size.x * 0.36, in.size.y * 0.34), o = float2(in.size.x * 0.5, in.size.y * 0.42);
    float3 page = mix(float3(0.99), float3(0.15, 0.155, 0.175), g.dark);
    c = mix(c, page, edge(round_rect(P - o, half_size, 10.0), g));
    float3 ink = mix(float3(0.80, 0.82, 0.85), float3(0.29, 0.30, 0.34), g.dark);
    for (int i = 0; i < 9; i++) {
        float y = o.y - half_size.y + 34.0 + i * 24.0, l = half_size.x * (1.0 + 0.75 * random_value(float2(i, 3))) - 40.0;
        c = mix(c, ink, edge(round_rect(P - float2(o.x - half_size.x + 28.0 + l * 0.5, y), float2(l * 0.5, 4.0), 4.0), g));
    }
    if (g.target.x >= 0.0) c = mix(c, float3(0.2, 0.5, 1.0), edge(round_rect(P - g.target, float2(1.0, 9.0), 1.0), g));
    return color(c, 1.0);
}
