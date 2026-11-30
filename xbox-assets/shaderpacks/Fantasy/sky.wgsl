fn sky(input: SkyInput) -> vec4<f32> {
    let dir = fn_safe_normalize(input.direction);
    let sun_dir = fn_safe_normalize(frame.sun_direction);
    let moon_dir = fn_safe_normalize(frame.moon_direction);

    let day_t = clamp(sun_dir.y * 2.4 + 0.35, 0.0, 1.0);
    let golden_t = clamp(1.0 - abs(sun_dir.y) * 4.0, 0.0, 1.0);
    let horizon = pow(1.0 - clamp(abs(dir.y), 0.0, 1.0), 2.6);

    let day_zenith = vec3<f32>(0.14, 0.44, 0.96);
    let day_horizon = vec3<f32>(0.56, 0.84, 1.04);
    let golden_horizon = vec3<f32>(1.18, 0.56, 0.36);
    let night_zenith = vec3<f32>(0.03, 0.05, 0.16);
    let night_horizon = vec3<f32>(0.10, 0.14, 0.32);

    let zenith = mix(night_zenith, day_zenith, day_t);
    var horiz = mix(night_horizon, day_horizon, day_t);
    horiz = mix(horiz, golden_horizon, golden_t * 0.72 * (1.0 - frame.rain * 0.8));

    var col = mix(zenith, horiz, horizon);
    col = mix(input.color.rgb, col, 0.68);

    let sun_dot = max(dot(dir, sun_dir), 0.0);
    let ray_angle = atan2(dir.x - sun_dir.x, dir.z - sun_dir.z);
    let rays = 0.85 + 0.15 * sin(ray_angle * 10.0 + frame.time * 0.35);
    let sun_halo = (pow(max(sun_dot, 0.0001), 7.0) * 0.34 * rays + pow(sun_dot, 72.0) * 0.75) * (1.0 - frame.rain * 0.9);
    let sun_col = mix(vec3<f32>(1.15, 0.52, 0.24), vec3<f32>(1.12, 0.98, 0.76), day_t);
    col += sun_col * sun_halo;

    let moon_dot = max(dot(dir, moon_dir), 0.0);
    col += vec3<f32>(0.24, 0.36, 0.72) * pow(max(moon_dot, 0.0001), 16.0) * (1.0 - day_t) * 0.45;

    return vec4<f32>(max(col, vec3<f32>(0.0)), input.color.a);
}
