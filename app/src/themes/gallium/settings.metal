// The ingot of the settings: polished metal, light at night, dark by day, to stand out on the plate.
// Parameters: 0 margin around it, 1 radius, 2 night, 3 place (the reflections slide with the motion).
CANVAS(lingot) {
    float2 half_size = in.size * 0.5 - p[0], c = in.pos - in.size * 0.5;
    float night = p[2];
    float d = continuous_rect(c, half_size, p[1], 3.0);
    float shadow = 0.42 * exp(-pow(max(continuous_rect(c - float2(0.0, 3.0), half_size, p[1], 3.0), 0.0) / 7.0, 2.0));
    float x = c.x / half_size.x, y = c.y / half_size.y;
    float v = x * 1.7 + 0.22 * y + p[3] * 0.55;
    float reflection = 0.5 + 0.5 * sin(v * 2.6 + 0.8) + 0.25 * sin(v * 6.1 + 1.0);
    float3 light = mix(float3(0.67, 0.70, 0.755), float3(0.955, 0.965, 0.985), saturate(reflection));
    float3 deep = mix(float3(0.10, 0.108, 0.125), float3(0.27, 0.285, 0.32), saturate(reflection));
    float3 rgb = mix(deep, light, night) + 0.035 * (-y) + metal_grain(in.position.xy) * 0.012;
    float r = max(-d, 0.0);
    rgb += mix(0.30, 0.18, night) * gauss((r - 0.9) * 1.3) * saturate(0.35 - y);
    rgb -= 0.12 * gauss((r - 0.9) * 1.1) * saturate(y);
    return on(color(saturate(rgb), edge(d, g)), color(float3(0.0, 0.0, 0.02), shadow * mix(0.6, 1.0, night)));
}

// The settings window sucked into the drop, drawn from the outside in: for each point of the funnel, where it
// was in the window. Each row falls on its own time, the lowest first, and narrows as it falls.
// Parameters: 0 how much is gone, 1 progress, 2-3 drop, 4-7 panel (x, y, width, height), 8 seconds.
// Places are within the group.
struct Row { float y, width, fall; };
static inline Row row_at(float v, float k, float top, float high, float drop) {
    float a = pow(saturate(k * 1.75 - (1.0 - v) * 0.75), 2.1);
    return {mix(top + v * high, drop, a), mix(1.0, 0.03, 1.0 - pow(1.0 - pow(saturate(a * 1.12), 0.8), 2.1)), a};
}
CANVAS(swallow) {
    // With the margin that holds the shadow.
    float k = p[1], top = p[5] - 30.0, high = p[7] + 60.0;
    float2 at = in.pos;
    // The rows keep their order: a binary search finds the one that is here now.
    float low = 0.0, up = 1.0;
    for (int i = 0; i < 14; i++) { float m = 0.5 * (low + up); if (row_at(m, k, top, high, p[3]).y < at.y) low = m; else up = m; }
    float v = 0.5 * (low + up);
    Row r = row_at(v, k, top, high, p[3]);
    // Above the first row or below the last: nothing left there.
    float inside = edge(row_at(0.0, k, top, high, p[3]).y - at.y, g) * edge(at.y - row_at(1.0, k, top, high, p[3]).y, g);
    float sway = 22.0 * r.fall * (1.0 - r.fall) * sin(v * 5.0 - p[8] * 16.0);
    float2 from = float2(p[2] + (at.x - p[2] - sway) / r.width, top + v * high);
    float4 c = tex.sample(linzero, in.uvtex + (from - at) * q.texPerPt);
    // The metal melts as it falls: the mirror of a drop as large as the panel.
    float2 half_size = float2(p[6], p[7]) * 0.5, o = from - float2(p[4], p[5]) - half_size;
    float2 u = o / (2.0 * half_size * float2(0.70, 0.74));
    float2 waves = float2(cos(3.2 * u.x + 1.6 * u.y + 1.05), sin(3.6 * u.x - 4.1 * u.y + 1.155));
    float zeta = sqrt(max(0.001, 1.0 - dot(u, u)));
    float3 mercury = mirror(reflect(float3(0.0, 0.0, -1.0), normalize(float3(u + waves * 0.31 * zeta, zeta))));
    float depth = -round_rect(o, half_size, 18.0) * r.width;
    float plate = saturate(0.5 + depth * g.scale);
    // The dark outline of the drop: without it, the mirror melts into a white page.
    mercury = mix(mercury, float3(0.07, 0.09, 0.13), 0.8 * (1.0 - smoothstep(0.3, 1.3, depth)));
    c = mix(c, color(saturate(mercury), plate), smoothstep(0.01, 0.16, r.fall));
    return c * inside * (1.0 - p[0]);
}
