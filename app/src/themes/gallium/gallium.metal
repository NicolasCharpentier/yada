// Engraved Gallium: a drop of mirror metal that listens, spreads, cools into an engraved panel, then
// melts again and runs to the field.
// Light: calm chrome. Night: anodized metal. The reflected studio is virtual.
//
// Parameters of `body`: 0-1 center, 2-3 half size, 4 cold, 5 opening, 6 opacity, 7 voice, 8 tilt, 9 last
// light (finalizing), 10-12 validation passages, 13 liquid time, 14 ridge time, 15-16 layer origin, 17
// night (0 to 1), 18 red light under the panel (0 to 1; only "Reflet" has one).
static inline float gauss(float x) { return exp(-x * x); }
static inline float metal_grain(float2 p) {
    float2 q = fract(p * float2(0.103, 0.108));
    q += dot(q, q.yx + 19.19);
    return fract((q.x + q.y) * q.y) - 0.5;
}
// White ceiling, black horizon and two side reflectors, one warm and the other cold.
static inline float3 mirror(float3 v) {
    float x = v.x;
    float y = v.y + 0.33 * x + 0.18 * sin(4.5 * x + 1.6 * v.z);
    float3 sky = float3(0.90, 0.94, 1.0) - 0.64 * smoothstep(-0.88, 0.0, y);
    float3 ground = mix(float3(0.028, 0.04, 0.075), float3(0.85, 0.89, 0.95), smoothstep(0.12, 0.68, y));
    float3 c = mix(sky, ground, smoothstep(-0.022, 0.023, y));
    c = mix(c, float3(1.0), smoothstep(-0.5, -0.43, y) * (1.0 - smoothstep(-0.18, -0.158, y)));
    c = mix(c, float3(0.036, 0.045, 0.064), smoothstep(0.70, 0.86, y));
    c += float3(0.8, 0.9, 1.0) * gauss((y - 0.37) * 23.0);
    c += float3(1.0, 0.78, 0.56) * gauss((x + 0.79 + 0.14 * v.y) * 8.0) * 0.82;
    c += float3(0.45, 0.75, 1.0) * gauss((x - 0.81 - 0.21 * v.y) * 15.0);
    c = mix(c, float3(0.015, 0.023, 0.045), smoothstep(0.28, 0.34, v.z - 0.8 * x) * (1.0 - smoothstep(0.45, 0.53, v.z - 0.8 * x)) * 0.84);
    return mix(c, float3(0.25, 0.22, 0.54), 0.35 * gauss((y - 0.85) * 4.0));
}
CANVAS(body) {
    float2 center = float2(p[0], p[1]);
    float2 b = max(float2(0.1), float2(p[2], p[3]));
    float cold = p[4], opened = p[5], alpha = p[6], voice = p[7], theta = p[8], end = p[9];
    float t = p[13], s = p[14], night = p[17];
    float2 c0 = in.pos + float2(p[15], p[16]) - center;
    float2 q0 = float2(cos(theta) * c0.x + sin(theta) * c0.y, cos(theta) * c0.y - sin(theta) * c0.x);
    float2 u = float2(q0.x / b.x, q0.y / (b.y * mix(1.0 - 0.33 * theta * clamp(q0.x / b.x, -1.0, 1.0), 1.0, opened)));
    float warm = 1.0 - opened;
    // Waves along the radial direction, so as not to create a second outline.
    float2 dir = u / max(length(u), 0.72);
    float billow = sin(4.3 * dir.x + 1.6 * dir.y + t * 4.0) + 0.54 * cos(5.1 * dir.y - 3.1 * dir.x - t * 5.0);
    float deformation = warm * (0.084 + 0.078 * voice) * billow;
    float liquid = (length(u) - 1.0 + deformation) * min(b.x, b.y);
    float2 wave = float2(1.2 * sin(u.y * 2.0 + 1.4 * u.x), 0.93 * sin(4.0 * u.x + 1.4 * u.y) + 0.44 * cos(8.0 * u.x + u.y));
    // As it cools, the outline calms down: equal 18 pt corners, almost no ripple.
    float calm = smoothstep(0.2, 1.0, cold);
    float radius = mix(16.0 + 4.0 * u.x - 3.0 * u.y, 18.0, calm);
    // The last bath still molten runs within the lower lip.
    float heartbeat = voice * gauss((u.x - 0.64) * 5.5) * smoothstep(0.64, 1.0, u.y) * (1.0 - 0.6 * calm);
    float2 half_size = b + float2(0.0, 1.2 * heartbeat);
    float r = clamp(radius, 0.1, b.y);
    float2 e = abs(q0 + wave * (1.0 - 0.8 * calm)) - half_size + r;
    float plate = min(max(e.x, e.y), 0.0) + length(max(e, float2(0.0))) - r;
    float d = mix(liquid, plate, opened);
    float2 normal = normalize(float2(dfdx(d), dfdy(d)) + float2(0.00001));
    float depth = -d;
    float aa = 0.64 / g.scale;
    float coverage = 1.0 - smoothstep(-aa, aa, d);
    float bottom = clamp(c0.y / b.y, -1.0, 1.0);
    float wide = mix((length((q0 - float2(0.0, 3.0)) / b) - 1.0) * mix(min(b.x, b.y), sqrt(b.x * b.y), 0.72), d - 4.0 * bottom, opened);
    float scale = clamp(min(b.x, b.y) / 23.0, 0.07, 1.0);
    float shadow = (0.20 * gauss(max(0.0, wide) / (13.0 * scale)) + 0.24 * gauss(max(0.0, d - 1.6 * bottom * scale) / (3.0 * scale))) * sqrt(scale) * smoothstep(2.0, 6.0, b.x);
    if (d > aa) return color(float3(0.02, 0.032, 0.06), saturate(shadow * alpha));
    // The cold front passes from left to right.
    float f = smoothstep(-0.35, 0.35, 3.0 * cold - 1.5 - u.x);
    // The bead of liquid metal (12 pt) tightens into a thin rim (3 pt) behind the cold front, only once
    // the plate has formed: in the still round drop, it would draw a ring.
    float thickness = mix(12.0 + 2.5 * heartbeat, 3.0, f * smoothstep(0.75, 1.0, opened) * calm);
    float slope = max(0.0, 1.0 - depth / thickness);
    float2 waves = float2(cos(3.2 * u.x + 1.6 * u.y + 3.0 * t), sin(3.6 * u.x - 4.1 * u.y + 3.3 * t));
    float2 flat = normal * slope * (1.4 + 0.32 * sin(q0.x * 0.084 + u.y + 1.6 * s)) + 0.13 * u;
    float2 rho = u / max(0.56, 1.0 - deformation);
    float zeta = sqrt(max(0.001, 1.0 - dot(rho, rho)));
    float2 ball = rho + waves * 0.31 * zeta;
    float3 n = normalize(float3(mix(ball, flat, opened), mix(zeta, 1.0 - slope * 0.63, opened)));
    float3 env = mirror(reflect(float3(0.0, 0.0, -1.0), n));
    float curve = sin(u.x * 7.0 + u.y * 1.6) + 0.4 * sin(u.x * 13.0 + u.y);
    float sky = gauss((depth - thickness * (0.37 + 0.078 * curve)) * 3.8 / thickness);
    float3 reflection = env * (1.0 - 0.54 * f * sky * (0.6 + 0.4 * cos(u.x * 9.0 + u.y * 2.0)));
    float fy = clamp(q0.y / b.y, -1.0, 1.0);
    float fx = clamp(q0.x / b.x, -1.0, 1.0);
    float face = f * smoothstep(thickness * 0.26, thickness * 0.93, depth);
    // Night: behind the cold front, the mirror anodizes. Dark satin face, rim that keeps the studio
    // reflection but muted, light ridge almost gone, slanted grazing light.
    float k = f * calm;
    float moire = sin(fx * 2.4 + 0.7 + 0.8 * fy), moire2 = sin(fx * 5.3 - 1.1);
    float3 glows = float3(1.0, 0.80, 0.60) * gauss((fx + 0.95) * 7.0) + float3(0.55, 0.78, 1.0) * gauss((fx - 0.95) * 7.0);
    float top = smoothstep(-1.2, 1.0, fy);
    float3 dark = mix(float3(0.205, 0.21, 0.225), float3(0.112, 0.117, 0.128), top) * (1.0 - 0.04 * moire - 0.02 * moire2)
        + 0.03 * glows + float3(0.035, 0.037, 0.042) * gauss((fx * 0.8 - fy * 0.35 + 0.25) * 1.6);
    // Light: calm chrome, a light ceiling in a soft gradient and wide moires.
    float3 light = mix(float3(0.915, 0.925, 0.948), float3(0.80, 0.818, 0.85), top) * (1.0 - 0.03 * moire - 0.015 * moire2) + 0.07 * glows;
    float3 satin = mix(light, dark, night) + metal_grain(in.position.xy) * 0.006;
    float3 luster = reflection * mix(1.0, 0.5, k * night) + float3(0.018, 0.02, 0.024) * k * night;
    float ridge = mix(0.81, 0.3, k * night);
    float3 c = mix(luster, satin, face);
    c = mix(c, float3(0.93, 0.96, 1.0), ridge * gauss((depth - 0.79) * 2.3));
    c = mix(c, float3(0.07, 0.09, 0.13), 0.87 * (1.0 - smoothstep(0.0, 0.6, depth)));
    // Last light of finalizing, then validation lights along the rim, and the pass of the chisel: at each
    // validation, a wide glint sweeps the face.
    float flash = gauss((u.x + 1.36 - 2.72 * end + 0.07 * u.y) * 6.0), chisel = 0.0;
    for (int i = 10; i < 13; i++) {
        float x = u.x + 1.5 - 3.0 * p[i];
        flash += 0.38 * gauss(x * 6.0);
        chisel += gauss(x * 4.0);
    }
    c += mix(float3(0.41, 0.50, 0.68), float3(0.30, 0.32, 0.36), night) * flash * gauss((depth - 4.0) * 0.34) * (1.0 - 0.6 * face);
    c = mix(c, mix(float3(0.98, 0.99, 1.0), float3(0.30, 0.31, 0.34), night), 0.45 * chisel * face);
    // A red light under the panel: a stroke along the lower edge, a faint pool on the face.
    if (p[18] > 0.0) {
        float3 red = mix(float3(0.86, 0.10, 0.07), float3(1.0, 0.20, 0.14), night);
        float glow = p[18] * smoothstep(0.5, 1.0, opened), stroke = 1.0 - smoothstep(0.6, 4.2, depth);
        c = mix(c, red, glow * stroke * smoothstep(0.55, 0.95, fy) * min(1.0, 0.95 * gauss(c0.x / 46.0) + 0.30 * gauss(c0.x / 120.0)));
        c = mix(c, red, glow * face * 0.20 * gauss(c0.x / 84.0) * exp(-(b.y - c0.y) / 13.0));
    }
    return color(saturate(c), saturate(mix(shadow, 1.0, coverage) * alpha));
}

// Engraved text. Light = revisable, deep = settled.
// Parameters: 0 depth, 1 opacity, 2 night, 3 chisel (0 to 1), 4 left edge and 5 width of the frame the
// chisel uncovers (from the start of the text), 6 baseline within the line, 7 font size, 8 top of this
// line within the block and 9 height of the block (gradient).
static inline float3 rvb(uint c) { return float3((c >> 16) & 255, (c >> 8) & 255, c & 255) / 255.0; }
// Coverage of a letter shifted by `o` points and thickened by `e` the way CoreText does it: the sides
// move out by `e`, the top rises by twice as much, the bottom does not move.
static inline float letter(CanvasIn in, constant CanvasQuad &q, texture2d<float> tex, float2 o, float e) {
    float a = max(text_at(in, q, tex, o + float2(-e, 0.0)).r, text_at(in, q, tex, o + float2(e, 0.0)).r);
    float b = max(text_at(in, q, tex, o + float2(-e, -2.0 * e)).r, text_at(in, q, tex, o + float2(e, -2.0 * e)).r);
    return max(a, b);
}
CANVAS(engraved) {
    float prof = p[0], night = p[2];
    float3 top = mix(mix(rvb(0x4C535D), rvb(0x0A0C0F), prof), mix(rvb(0x9198A1), rvb(0xF4F6F8), prof), night);
    float3 bottom = mix(mix(rvb(0x6C737D), rvb(0x30353D), prof), mix(rvb(0x737A83), rvb(0xB9C0C8), prof), night);
    // Light ink is thickened more than dark ink; by 0.3 pixel at most.
    float e = min(p[7] * g.scale * mix(0.0058, mix(0.0083, 0.0158, prof), night), 0.3) / g.scale;
    float2 lp = in.pos - float2(q.text.w, q.text.w + q.text.z - p[6]);     // line coordinates
    float k = saturate(((lp.y + p[8]) / p[9] - 0.3) / 0.55);
    float4 r = color(mix(top, bottom, k), letter(in, q, tex, float2(0.0), e));
    // Light: lower lip that catches the light, then upper wall in shadow if it is deep.
    if (night < 1.0) {
        float lip = letter(in, q, tex, float2(0.0, mix(0.6, 0.75, prof)), e) * mix(0.75, 0.9, prof);
        float wall = letter(in, q, tex, float2(0.0, -0.45), e) * 0.55 * prof;
        float4 hollow = on(color(rvb(0x3A4048), wall), color(float3(1.0), lip));
        r = on(r, hollow * (1.0 - night));
    }
    // Night: the engraving uncovers the light metal; sharp shadow above, grey lip below.
    if (night > 0.0) {
        float wall = letter(in, q, tex, float2(0.0, -0.55), e) * 0.85 * prof;
        float lip = letter(in, q, tex, float2(0.0, 0.6), e) * mix(0.25, 0.45, prof);
        float4 hollow = on(color(rvb(0x5E646C), lip), color(float3(0.0), wall));
        r = on(r, hollow * night);
    }
    if (p[3] < 1.0) {
        float tip = p[5] * p[3] + 2.0, x = lp.x - p[4];
        r *= smoothstep(0.0, 3.0, tip - x) * step(-1.0, x);
    }
    return r * p[1];
}
