fn weather(input: WeatherInput) -> vec4<f32> {
    let sun_dir = fn_safe_normalize(frame.sun_direction);
    let day_factor = clamp(sun_dir.y * 2.4 + 0.35, 0.0, 1.0);
    let twilight = clamp(1.0 - abs(sun_dir.y) * 4.2, 0.0, 1.0);

    let dist = length(input.position);
    let near_fade = smoothstep(0.45, 1.85, dist);
    let far_fade = 1.0 - smoothstep(28.0, 44.0, dist);
    let dist_mask = near_fade * far_fade;

    // Regen trägt im Basisfarbwert einen Blauanteil, Schnee ist neutral weiß
    let is_rain = smoothstep(0.02, 0.08, input.color.b - input.color.r);

    let rain_cool = vec3<f32>(0.48, 0.56, 0.72) * (0.35 + 0.65 * day_factor);
    let rain_warm_sheen = mix(vec3<f32>(0.95, 0.58, 0.28), vec3<f32>(1.0, 0.84, 0.58), day_factor * (1.0 - twilight * 0.6));
    let rain_col = mix(rain_cool, rain_warm_sheen, 0.42 + 0.28 * twilight);

    let snow_col = mix(vec3<f32>(0.42, 0.52, 0.74), vec3<f32>(0.88, 0.94, 1.0), day_factor);

    let final_rgb = mix(snow_col, rain_col, is_rain) * input.color.rgb;
    let base_alpha = input.color.a * dist_mask * mix(0.82, 0.72, is_rain);
    let final_alpha = clamp(base_alpha, 0.0, 0.85);

    return vec4<f32>(clamp(final_rgb, vec3<f32>(0.0), vec3<f32>(0.95)), final_alpha);
}
