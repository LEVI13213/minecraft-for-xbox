fn perf_safe_normalize(v: vec3<f32>) -> vec3<f32> {
    let len2 = dot(v, v);
    if (len2 < 1e-8) {
        return vec3<f32>(0.0, 1.0, 0.0);
    }
    return v * inverseSqrt(len2);
}

fn sky(input: SkyInput) -> vec4<f32> {
    let dir = perf_safe_normalize(input.direction);
    let up = clamp(dir.y, -1.0, 1.0);
    let horiz = 1.0 - abs(up);
    let horiz2 = horiz * horiz;

    if (frame.dimension == -1) {
        let col = mix(vec3<f32>(0.14, 0.03, 0.02), vec3<f32>(0.34, 0.09, 0.05), horiz2);
        return vec4<f32>(col, input.color.a);
    }

    if (frame.dimension == 1) {
        let col = mix(vec3<f32>(0.03, 0.01, 0.06), vec3<f32>(0.15, 0.07, 0.22), horiz2);
        return vec4<f32>(col, input.color.a);
    }

    let sun_dir = perf_safe_normalize(frame.sun_direction);
    let moon_dir = perf_safe_normalize(frame.moon_direction);
    let day = clamp(sun_dir.y * 2.5 + 0.35, 0.0, 1.0);
    let weather = clamp(frame.rain * 0.75 + frame.thunder * 0.25, 0.0, 1.0);

    let zenith = mix(vec3<f32>(0.04, 0.07, 0.14), vec3<f32>(0.34, 0.56, 0.88), day);
    let horizon = mix(vec3<f32>(0.08, 0.12, 0.22), vec3<f32>(0.62, 0.76, 0.90), day);
    var col = mix(zenith, horizon, horiz2);

    if (up > 0.08) {
        let cloud_uv = dir.xz / (up + 0.25);
        let c_wave = sin(cloud_uv.x * 2.1 + frame.time * 0.03) * cos(cloud_uv.y * 2.1 - frame.time * 0.02);
        let cloud_mask = smoothstep(0.28, 0.65, c_wave) * smoothstep(0.08, 0.35, up);
        let cloud_col = mix(vec3<f32>(0.14, 0.18, 0.26), vec3<f32>(0.88, 0.91, 0.95), day);
        col = mix(col, cloud_col, cloud_mask * 0.45 * (1.0 - weather));
    }

    let storm_col = vec3<f32>(0.24, 0.27, 0.32) * (0.35 + 0.65 * day);
    col = mix(col, storm_col, weather * 0.82);

    let moon_dot = max(dot(dir, moon_dir), 0.0);
    let moon_glow = pow(max(moon_dot, 1e-4), 24.0) * 0.18 * (1.0 - day) * (1.0 - weather);
    col += vec3<f32>(0.42, 0.58, 0.86) * moon_glow;

    let sun_dot = max(dot(dir, sun_dir), 0.0);
    let sun_vis = (1.0 - weather * 0.9) * smoothstep(-0.06, 0.05, sun_dir.y);
    let sun_disc = smoothstep(0.9980, 0.9994, sun_dot) * sun_vis;
    let sun_col = mix(vec3<f32>(1.0, 0.60, 0.28), vec3<f32>(1.0, 0.96, 0.86), day);
    col = min(col, vec3<f32>(0.88)) + sun_col * (sun_disc * 1.6);

    return vec4<f32>(clamp(col, vec3<f32>(0.0), vec3<f32>(2.5)), input.color.a);
}
