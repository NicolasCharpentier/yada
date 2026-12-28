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
