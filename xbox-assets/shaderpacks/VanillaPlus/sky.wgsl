fn vp_sky_hash(p: vec3<f32>) -> f32 {
    var q = fract(p * vec3<f32>(0.1031, 0.1030, 0.0973));
    q += dot(q, q.yxz + vec3<f32>(33.33));
    return fract((q.x + q.y) * q.z);
}

fn sky(input: SkyInput) -> vec4<f32> {
    let dir = vp_safe_normalize(input.direction);
    let up = clamp(dir.y, -1.0, 1.0);
    let horizon_factor = pow(max(1.0 - abs(up), 1e-4), 3.2);

    // Dimensionen: -1 = Nether, 1 = End, 0 = Overworld
    if (frame.dimension == -1) {
        let nether_zenith = vec3<f32>(0.14, 0.03, 0.02);
        let nether_horizon = mix(frame.fog_color, vec3<f32>(0.34, 0.09, 0.05), 0.65);
        let col = mix(nether_zenith, nether_horizon, horizon_factor);
        return vec4<f32>(clamp(col, vec3<f32>(0.0), vec3<f32>(0.85)), input.color.a);
    }

    if (frame.dimension == 1) {
        let end_zenith = vec3<f32>(0.03, 0.01, 0.06);
        let end_horizon = vec3<f32>(0.16, 0.08, 0.24);
        var col = mix(end_zenith, end_horizon, horizon_factor);
        let neb_wave = sin(dir.x * 5.0 + dir.z * 4.0) * cos(dir.y * 6.0 - dir.x * 3.0);
        col += vec3<f32>(0.08, 0.03, 0.14) * max(neb_wave, 0.0) * (1.0 - horizon_factor);
        return vec4<f32>(clamp(col, vec3<f32>(0.0), vec3<f32>(0.85)), input.color.a);
    }

    let sun_dir = vp_safe_normalize(frame.sun_direction);
    let moon_dir = vp_safe_normalize(frame.moon_direction);
    let sun_amount = max(dot(dir, sun_dir), 0.0);
    let moon_amount = max(dot(dir, moon_dir), 0.0);

    let day_factor = clamp(sun_dir.y * 2.5 + 0.35, 0.0, 1.0);
    let sunset_factor = clamp(1.0 - abs(sun_dir.y) * 4.5, 0.0, 1.0) * (1.0 - frame.rain * 0.75);
    let weather_cover = clamp(frame.rain * 0.72 + frame.thunder * 0.28, 0.0, 1.0);

    let night_zenith = vec3<f32>(0.035, 0.06, 0.13);
    let day_zenith = mix(frame.sky_color * vec3<f32>(0.88, 0.96, 1.06), vec3<f32>(0.36, 0.56, 0.88), 0.35);
    var zenith_tint = mix(night_zenith, day_zenith, day_factor);

    let night_horizon = vec3<f32>(0.07, 0.11, 0.21);
    let day_horizon = mix(frame.fog_color, vec3<f32>(0.68, 0.80, 0.92), 0.40);
    let warm_peach = vec3<f32>(0.96, 0.54, 0.28);
    var horizon_tint = mix(night_horizon, day_horizon, day_factor);
    horizon_tint = mix(horizon_tint, warm_peach, sunset_factor * 0.62);

    var base_sky = mix(input.color.rgb * 0.78, zenith_tint, 0.45);
    base_sky = mix(base_sky, horizon_tint, horizon_factor * 0.68);

    // Wolkendecke verdichten bei Regen/Gewitter (weicher Übergang zum Horizont)
    let storm_col = mix(vec3<f32>(0.22, 0.25, 0.30), vec3<f32>(0.10, 0.11, 0.14), frame.thunder) * (0.35 + 0.65 * day_factor);
    let cloud_veil = smoothstep(-0.05, 0.45, up) * weather_cover;
    base_sky = mix(base_sky, storm_col, cloud_veil * 0.85);

    // Basishimmel + Horizont auf <= 0.60 deckeln, damit nichts ausblutet
    let horizon_cap = mix(0.85, 0.58, horizon_factor);
    var col = min(max(base_sky, vec3<f32>(0.0)), vec3<f32>(horizon_cap));

    // Dezente Sterne bei Nacht (abgeschaltet bei Nachtsicht, Blindheit, Dunkelheit oder Regen)
    let effect_mask = clamp(1.0 - max(frame.night_vision, max(frame.blindness, frame.darkness)), 0.0, 1.0);
    let night_visibility = (1.0 - day_factor) * (1.0 - weather_cover) * effect_mask * smoothstep(0.05, 0.35, up);
    if (night_visibility > 0.01) {
        let star_cell = floor(dir * 260.0);
        let h = vp_sky_hash(star_cell);
        if (h > 0.9965) {
            let twinkle = 0.75 + 0.25 * sin(frame.time * 2.2 + h * 120.0);
            let star_strength = smoothstep(0.9965, 1.0, h) * night_visibility * twinkle * 0.65;
            col += vec3<f32>(0.82, 0.88, 1.0) * star_strength;
        }
    }

    // Sanftes Mondlicht
    let moon_glow = pow(max(moon_amount, 1e-4), 18.0) * 0.16 * (1.0 - day_factor) * (1.0 - weather_cover * 0.85);
    col += vec3<f32>(0.42, 0.56, 0.82) * moon_glow;

    // Sonnen-Halo (<= 1.0, gedämpft zum Horizont und bei Regen) + heller Sonnenkern (bis ~8.0 für Post-Bloom)
    let clear_sun = (1.0 - weather_cover * 0.92) * smoothstep(-0.08, 0.06, sun_dir.y);
    let sun_glow_color = mix(vec3<f32>(1.0, 0.55, 0.24), vec3<f32>(1.0, 0.96, 0.86), day_factor);

    let mie_outer = (pow(max(sun_amount, 1e-4), 10.0) * 0.24 + pow(max(sun_amount, 1e-4), 64.0) * 0.42) * clear_sun;
    let halo_horizon_damp = mix(1.0, 0.45, horizon_factor);
    col = min(col + sun_glow_color * mie_outer * halo_horizon_damp, vec3<f32>(0.96));

    let sun_disc = smoothstep(0.9982, 0.9995, sun_amount) * clear_sun;
    col += sun_glow_color * (sun_disc * 7.5);

    return vec4<f32>(max(col, vec3<f32>(0.0)), input.color.a);
}
