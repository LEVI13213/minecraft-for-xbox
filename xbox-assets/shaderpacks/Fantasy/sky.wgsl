fn fy_star_hash(p: vec3<f32>) -> f32 {
    var q = fract(p * vec3<f32>(0.1031, 0.1030, 0.0973));
    q += dot(q, q.yxz + vec3<f32>(33.33));
    return fract((q.x + q.y) * q.z);
}

fn sky(input: SkyInput) -> vec4<f32> {
    let dir = fn_safe_normalize(input.direction);
    let up = clamp(dir.y, -1.0, 1.0);
    let horizon_factor = pow(max(1.0 - abs(up), 1e-4), 2.8);

    // Dimensionen: -1 = Nether (rotgold), 1 = End (violett-türkis), 0 = Overworld
    if (frame.dimension == -1) {
        let nether_zenith = vec3<f32>(0.18, 0.03, 0.02);
        let nether_horizon = vec3<f32>(0.68, 0.24, 0.06);
        var col = mix(nether_zenith, nether_horizon, horizon_factor);
        let ember = fn_fbm(dir.xz * 4.5 + vec2<f32>(frame.time * 0.08, -frame.time * 0.06));
        col += vec3<f32>(0.28, 0.12, 0.02) * smoothstep(0.45, 0.85, ember) * (1.0 - horizon_factor * 0.4);
        return vec4<f32>(clamp(col, vec3<f32>(0.0), vec3<f32>(0.92)), input.color.a);
    }

    if (frame.dimension == 1) {
        let end_zenith = vec3<f32>(0.05, 0.02, 0.14);
        let end_mid = vec3<f32>(0.28, 0.10, 0.44);
        let end_horizon = vec3<f32>(0.10, 0.42, 0.46);
        var col = mix(end_zenith, end_mid, smoothstep(0.65, 0.12, abs(up)));
        col = mix(col, end_horizon, horizon_factor * 0.78);
        let aurora_uv = dir.xz / (abs(up) + 0.35);
        let aurora = fn_fbm(aurora_uv * 2.4 + vec2<f32>(frame.time * 0.04, frame.time * 0.03));
        col += vec3<f32>(0.08, 0.34, 0.38) * smoothstep(0.48, 0.82, aurora) * (1.0 - horizon_factor);
        return vec4<f32>(clamp(col, vec3<f32>(0.0), vec3<f32>(0.90)), input.color.a);
    }

    let sun_dir = fn_safe_normalize(frame.sun_direction);
    let moon_dir = fn_safe_normalize(frame.moon_direction);
    let sun_amount = max(dot(dir, sun_dir), 0.0);
    let moon_amount = max(dot(dir, moon_dir), 0.0);

    let day_factor = clamp(sun_dir.y * 2.4 + 0.35, 0.0, 1.0);
    let twilight = clamp(1.0 - abs(sun_dir.y) * 4.2, 0.0, 1.0) * (1.0 - frame.rain * 0.75);
    let weather_cover = clamp(frame.rain * 0.74 + frame.thunder * 0.26, 0.0, 1.0);

    // Märchenhafter Verlauf: Bernstein/Gold -> klares Azur/Abendrot -> tiefes Blau
    let night_indigo = vec3<f32>(0.02, 0.035, 0.11);
    let day_indigo = vec3<f32>(0.18, 0.44, 0.96);
    let dusk_indigo = vec3<f32>(0.14, 0.16, 0.44);
    var zenith_col = mix(night_indigo, day_indigo, day_factor);
    zenith_col = mix(zenith_col, dusk_indigo, twilight * 0.65);

    let mid_magenta = mix(vec3<f32>(0.05, 0.07, 0.19), vec3<f32>(0.42, 0.68, 1.02), day_factor);
    let dusk_magenta = vec3<f32>(0.88, 0.36, 0.46);
    let mid_col = mix(mid_magenta, dusk_magenta, twilight * 0.72);

    let night_horizon = vec3<f32>(0.05, 0.08, 0.20);
    let day_horizon = vec3<f32>(0.72, 0.88, 1.08);
    let amber_gold = vec3<f32>(1.28, 0.64, 0.24);
    var horizon_col = mix(night_horizon, day_horizon, day_factor);
    horizon_col = mix(horizon_col, amber_gold, twilight * 0.85);

    let mid_band = smoothstep(0.02, 0.38, abs(up)) * (1.0 - smoothstep(0.38, 0.85, abs(up)));
    var col = mix(zenith_col, mid_col, mid_band * 0.85);
    col = mix(col, horizon_col, horizon_factor);

    // Sterne in der Nacht (abgeschaltet bei Nachtsicht, Blindheit, Dunkelheit oder Regen)
    let effect_mask = clamp(1.0 - max(frame.night_vision, max(frame.blindness, frame.darkness)), 0.0, 1.0);
    let star_vis = (1.0 - day_factor) * (1.0 - weather_cover) * effect_mask * smoothstep(0.06, 0.38, up);
    if (star_vis > 0.01) {
        let cell = floor(dir * 270.0);
        let h = fy_star_hash(cell);
        if (h > 0.9960) {
            let twinkle = 0.72 + 0.28 * sin(frame.time * 2.4 + h * 140.0);
            let star_col = mix(vec3<f32>(0.76, 0.86, 1.0), vec3<f32>(1.0, 0.90, 0.74), fract(h * 37.0));
            col += star_col * (smoothstep(0.9960, 1.0, h) * star_vis * twinkle * 0.78);
        }
    }

    // Voluminöse Wolken in 2 Lagen mit warmen Goldrändern
    if (up > 0.03) {
        let proj = dir.xz / (up + 0.22);
        let layer1 = fn_fbm(proj * 1.15 + vec2<f32>(frame.time * 0.022, -frame.time * 0.015));
        let layer2 = fn_fbm(proj * 2.35 + vec2<f32>(-frame.time * 0.031, frame.time * 0.024) + vec2<f32>(4.2, 8.7));
        let cloud_density = layer1 * 0.65 + layer2 * 0.35;

        let cover_bias = mix(0.46, 0.24, weather_cover);
        let cloud_alpha = smoothstep(cover_bias, cover_bias + 0.32, cloud_density) * smoothstep(0.03, 0.28, up);
        let rim_factor = smoothstep(cover_bias, cover_bias + 0.14, cloud_density) * (1.0 - smoothstep(cover_bias + 0.14, cover_bias + 0.34, cloud_density));

        let cloud_core_day = mix(vec3<f32>(0.42, 0.38, 0.56), vec3<f32>(0.88, 0.88, 0.94), smoothstep(0.35, 0.75, layer2));
        let cloud_core_night = vec3<f32>(0.08, 0.09, 0.20);
        var cloud_base = mix(cloud_core_night, cloud_core_day, day_factor);
        cloud_base = mix(cloud_base, vec3<f32>(0.22, 0.24, 0.30) * (0.35 + 0.65 * day_factor), weather_cover * 0.85);

        let gold_rim = mix(vec3<f32>(1.0, 0.56, 0.20), vec3<f32>(1.0, 0.86, 0.56), day_factor) * (0.35 + 0.65 * pow(max(sun_amount, 1e-4), 3.0));
        let rim_strength = rim_factor * (0.35 + 0.65 * twilight + 0.35 * day_factor) * (1.0 - weather_cover * 0.85);
        let cloud_final = cloud_base + gold_rim * rim_strength * 0.72;

        col = mix(col, cloud_final, cloud_alpha * mix(0.76, 0.94, weather_cover));
    }

    // Saphir-Mondschein
    let moon_glow = pow(max(moon_amount, 1e-4), 16.0) * 0.20 * (1.0 - day_factor) * (1.0 - weather_cover * 0.85);
    col += vec3<f32>(0.36, 0.52, 0.88) * moon_glow;

    // Sonnen-Halo (<= 0.95) und helle Sonnenscheibe (bis ~8.0 für Post-Bloom)
    let clear_sun = (1.0 - weather_cover * 0.92) * smoothstep(-0.08, 0.06, sun_dir.y);
    let sun_tint = mix(vec3<f32>(1.0, 0.52, 0.20), vec3<f32>(1.0, 0.94, 0.78), day_factor);
    let mie = (pow(max(sun_amount, 1e-4), 9.0) * 0.26 + pow(max(sun_amount, 1e-4), 56.0) * 0.44) * clear_sun;
    col = min(col + sun_tint * mie * mix(1.0, 0.50, horizon_factor), vec3<f32>(0.95));

    let sun_disc = smoothstep(0.9981, 0.9995, sun_amount) * clear_sun;
    col += sun_tint * (sun_disc * 7.8);

    return vec4<f32>(max(col, vec3<f32>(0.0)), input.color.a);
}
