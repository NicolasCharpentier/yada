// The permissions card: Yada's glass, continuous corners, shadow, hairlines and top reflection. The
// canvas cannot see the desktop: the veil replaces the blurred glass of macOS.
// Parameters: 0-1 center, 2-3 half size, 4 radius, 5 night.
static inline float bubble(float2 p, float2 half_size, float r, float n) {
    float2 q = abs(p) - (half_size - r), m = max(q, float2(0.0001));
    return pow(pow(m.x, n) + pow(m.y, n), 1.0 / n) + min(max(q.x, q.y), 0.0) - r;
}
static inline float hairline(float d) { return 1.0 - smoothstep(0.55, 1.05, abs(d)); }
CANVAS(glass) {
    float2 q0 = in.pos - float2(p[0], p[1]), half_size = float2(p[2], p[3]);
    float r = p[4], night = p[5];
    const float n = 2.75, bevel = 10.0;
    float3 veil = mix(float3(0.985, 0.985, 0.992), float3(0.065, 0.070, 0.090), night);
    float hairline_c = mix(0.62, 0.12, night), hairline_s = mix(0.11, 0.30, night), reflection = mix(0.56, 0.18, night);
    float shadow = mix(0.20, 0.34, night), volume = mix(0.04, 0.028, night);
    // Fade along the four edges of the layer.
    float2 b = min(in.pos, in.size - in.pos);
    float fade = smoothstep(0.0, 5.0, b.x) * smoothstep(0.0, 5.0, b.y);
    float d = bubble(q0, half_size, r, n), aa = 0.5 / max(g.scale, 1.0);
    float coverage = 1.0 - smoothstep(-aa, aa, d);
    float2 v = float2(bubble(q0 + float2(0.6, 0.0), half_size, r, n) - bubble(q0 - float2(0.6, 0.0), half_size, r, n),
                      bubble(q0 + float2(0.0, 0.6), half_size, r, n) - bubble(q0 - float2(0.0, 0.6), half_size, r, n));
    float top = length(v) > 0.0001 ? -normalize(v).y : 1.0;
    // Shadow: a sharp, short contact, and a wide, soft ambience.
    float x_amb = max(bubble(q0 - float2(0.0, 9.0), half_size - 2.0, r - 2.0, n), 0.0) / 24.0;
    float x_con = max(bubble(q0 - float2(0.0, 1.0), half_size, r, n), 0.0) / 2.6;
    float4 s = color(float3(0.0, 0.0, 0.02), saturate(shadow * (exp(-x_amb * x_amb * 1.6) * 0.72 + exp(-x_con * x_con * 1.4) * 0.34)) * (1.0 - coverage));
    s = on(color(float3(0.0), hairline(d - 0.5) * (1.0 - coverage) * hairline_s), s);
    if (coverage > 0.0005) {
        float withdrawal = max(-d, 0.0), border = 1.0 - smoothstep(0.0, bevel, withdrawal);
        float yn = clamp(q0.y / half_size.y, -1.0, 1.0), h = max(top, 0.0), k = max(-top, 0.0);
        float4 c = color(veil, 0.94);
        c = on(color(float3(1.0), max(-yn, 0.0) * volume), c);
        c = on(color(float3(0.0), max(yn, 0.0) * volume * 0.6), c);
        float blade = exp(-(withdrawal - 0.9) * (withdrawal - 0.9) / 1.6);
        c = on(color(float3(1.0), reflection * (blade * (h * h * 0.85 + k * k * 0.26) + border * border * h * 0.18)), c);
        c = on(color(float3(1.0), hairline(withdrawal - 0.5) * hairline_c * (0.60 + 0.40 * h)), c);
        s = on(c * coverage, s);
    }
    return s * fade;
}

// Plain text, thickened as CoreText does. Parameters: 0-3 color, 4 font size.
CANVAS(ink) {
    float3 l = to_linear(float3(p[0], p[1], p[2]));
    float q4 = round(4.0 * dot(l, float3(0.2126, 0.7152, 0.0722))) * 0.25;
    float e = min(p[4] * g.scale * (0.0058 + 0.01 * q4), 0.3) / g.scale;
    return color(float3(p[0], p[1], p[2]), p[3] * letter(in, q, tex, float2(0.0), e));
}
