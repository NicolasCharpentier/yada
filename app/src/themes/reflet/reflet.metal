// Reflet: the recording light and the shot that sends the text. The panel is Gallium's.

static inline float3 tint(uint c) { return float3((c >> 16) & 255, (c >> 8) & 255, c & 255) / 255.0; }

// The recording light: a small, barely domed disc with a short halo. Off, it is grey.
// p: 0-1 center in the layer, 2 radius, 3 lit (0 to 1), 4 halo strength, 5 opacity
CANVAS(lamp) {
    float2 c = in.pos - float2(p[0], p[1]);
    float r = max(p[2], 0.01), lit = p[3];
    float3 heart = mix(tint(0xA9ACB2), tint(0xFF6A58), lit);
    float3 middle = mix(tint(0x85888F), tint(0xF93526), lit);
    float3 rim = mix(tint(0x63666D), tint(0xDB1F14), lit);
    float k = length(c + float2(0.25, 0.35) * r) / (1.43 * r);
    float3 disc = mix(mix(heart, middle, saturate(k / 0.55)), rim, saturate((k - 0.55) / 0.45));
    float far = saturate((length(c) - 0.8 * r) / (2.6 * r));
    float halo = far < 0.4 ? mix(0.42, 0.13, far / 0.4) : 0.13 * (1.0 - smoothstep(0.4, 1.0, far));
    float4 glow = color(tint(0xFF3828), saturate(halo * p[4] * lit));
    return on(color(disc, edge(length(c) - r, g)), glow) * p[5];
}

// The shot: a thin ray from the light to the caret, and its impact.
// p: 0-1 tail and 2-3 tip of the ray, 4-5 light, 6-7 caret, 8 ray, 9 impact (0 to 1)
CANVAS(shot) {
    float2 a = float2(p[0], p[1]), b = float2(p[2], p[3]), light = float2(p[4], p[5]), caret = float2(p[6], p[7]);
    float2 ab = b - a, path = caret - light;
    float d = length(in.pos - a - ab * saturate(dot(in.pos - a, ab) / max(dot(ab, ab), 0.0001)));
    // Fainter near the light, full at the caret.
    float strength = p[8] * mix(0.35, 1.0, saturate(dot(in.pos - light, path) / max(dot(path, path), 0.0001)));
    float3 red = tint(0xFF3C2C);
    float4 o = color(red, strength * 0.10 * edge(d - 3.5, g));
    o = on(color(red, strength * 0.24 * edge(d - 1.7, g)), o);
    o = on(color(red, strength * edge(d - 0.65, g)), o);
    float e = length(in.pos - caret), far = saturate(e / 20.0);
    float halo = far < 0.5 ? mix(0.6, 0.24, far / 0.5) : mix(0.24, 0.0, (far - 0.5) / 0.5);
    o = on(o, color(tint(0xFF3828), halo * p[9]));
    return on(color(tint(0xFFD6CC), p[9] * edge(e - 1.7, g)), o);
}

// The settings window burnt away by the ray, which turns around the light: whole ahead of it, glowing for a
// moment behind it.
// Parameters: 0 how much is gone, 1 angle of the ray, 2-3 light in the group, 4 how much the ray bites.
CANVAS(burn) {
    float4 c = tex.sample(linzero, in.uvtex);
    float2 o = in.pos - float2(p[2], p[3]);
    float angle = atan2(-o.y, o.x);
    // Below the light, on the left, the angle goes on past the half turn.
    if (angle < -1.5708) angle += 6.28318;
    float behind = angle - p[1], ahead = edge(behind * length(o), g);
    float trail = saturate(1.0 - behind / 0.35);
    float4 ember = float4(mix(c.rgb, tint(0xFF3A28) * c.a, 0.8), c.a) * trail * trail * 0.8;
    return mix(c, mix(ember, c, ahead), p[4]) * (1.0 - p[0]);
}
