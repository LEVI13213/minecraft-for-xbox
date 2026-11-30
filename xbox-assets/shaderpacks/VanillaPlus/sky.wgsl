fn sky(input: SkyInput) -> vec4<f32> {
    let dir = vp_safe_normalize(input.direction);
    let sun_dir = vp_safe_normalize(frame.sun_direction);
    let sun_amount = max(dot(dir, sun_dir), 0.0);
    let day_factor = clamp(sun_dir.y * 2.5 + 0.35, 0.0, 1.0);
    let sunset_factor = clamp(1.0 - abs(sun_dir.y) * 4.5, 0.0, 1.0) * (1.0 - frame.rain * 0.7);

    let horizon_factor = pow(1.0 - clamp(abs(dir.y), 0.0, 1.0), 3.2);
    let zenith_tint = mix(vec3<f32>(0.04, 0.07, 0.14), frame.sky_color * vec3<f32>(0.92, 0.98, 1.08), day_factor);
    let horizon_tint = mix(frame.fog_color, vec3<f32>(1.05, 0.56, 0.30), sunset_factor * 0.55);

    var col = mix(input.color.rgb, zenith_tint, 0.25);
    col = mix(col, horizon_tint, horizon_factor * 0.45);

    let mie = pow(max(sun_amount, 0.0001), 12.0) * 0.22 + pow(sun_amount, 96.0) * 0.55;
    let sun_glow_color = mix(vec3<f32>(1.0, 0.55, 0.25), vec3<f32>(1.0, 0.96, 0.86), day_factor);
    col += sun_glow_color * mie * (1.0 - frame.rain * 0.85);

    return vec4<f32>(max(col, vec3<f32>(0.0)), input.color.a);
}
