// Test theme of the core: a drop that becomes a panel. An example to read, not a design.

// p: 0-1 center, 2-3 half size, 4 radius, 5 opacity
CANVAS(body) {
    float2 c = in.pos - in.size * 0.5, half_size = float2(p[2], p[3]);
    float vivid = 1.0 - g.opening;                          // liquid while the panel is closed
    float wave = sin(c.x * 0.22 + g.time * 5.0) * cos(c.y * 0.19 - g.time * 4.0) * (1.0 + 5.0 * g.level) * vivid;
    float d = continuous_rect(c, half_size, p[4], 4.0) + wave;
    float3 light = mix(float3(1.0), float3(0.90, 0.91, 0.94), in.uv.y);
    float3 night = mix(float3(0.20, 0.21, 0.25), float3(0.11, 0.115, 0.14), in.uv.y);
    float3 rgb = mix(light, night, g.dark);
    // One glow follows the voice, another sweeps across during finalizing.
    float3 accent = mix(float3(0.25, 0.45, 1.0), float3(0.45, 0.65, 1.0), g.dark);
    rgb = mix(rgb, accent, 0.8 * vivid * smoothstep(-30.0, 10.0, -length(c) + 18.0 * g.level));
    if (g.phase == 3.0) rgb += 0.18 * exp(-pow((c.x / half_size.x - sin(g.age * 3.5)) * 3.0, 2.0));
    float rim = smoothstep(1.5, 0.0, -d);
    rgb = mix(rgb, mix(float3(1.0), float3(0.42, 0.44, 0.5), g.dark), 0.7 * rim);
    float shadow = 0.28 * exp(-max(round_rect(c - float2(0, 6), half_size, p[4]), 0.0) / 9.0);
    return on(color(rgb + grain(in.position.xy), edge(d, g)), color(float3(0), shadow)) * p[5];
}
