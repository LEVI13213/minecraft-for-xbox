fn perf_safe_normalize(v: vec3<f32>) -> vec3<f32> {
    let len2 = dot(v, v);
    if (len2 < 1e-8) {
        return vec3<f32>(0.0, 1.0, 0.0);
    }
    return v * inverseSqrt(len2);
}

fn perf_sample_shadow(world_rel: vec3<f32>) -> f32 {
    if (frame.has_shadow == 0u) {
        return 1.0;
    }
    let sh = shadow_position(world_rel);
    let in_bounds = all(sh.xy >= vec2<f32>(0.002)) && all(sh.xy <= vec2<f32>(0.998)) && (sh.z > 0.0) && (sh.z < 1.0);
    if (!in_bounds) {
        return 1.0;
    }

    let vis = textureSampleCompare(shadow_map, shadow_sampler, sh.xy, clamp(sh.z - 0.0008, 0.0, 1.0));
    let max_dist = max(frame.shadow_distance, 32.0);
    let dist_fade = smoothstep(max_dist * 0.75, max_dist * 0.98, length(world_rel.xz));
    return mix(vis, 1.0, dist_fade);
}

fn material(input: MaterialInput) -> Surface {
    let world_pos = input.position + frame.camera_position;
    let view_dir = perf_safe_normalize(-input.position);
    let light_dir = perf_safe_normalize(frame.light_direction);
    let sun_dir = perf_safe_normalize(frame.sun_direction);
    let day = clamp(sun_dir.y * 2.5 + 0.35, 0.0, 1.0);

    let shadow_vis = perf_sample_shadow(input.position);

    let is_lava = (input.fluid != 0u) && (input.emission >= 0.1);
    let is_water = (input.fluid != 0u) && !is_lava;

    if (is_water) {
        let w_phase = world_pos.x * 1.9 + world_pos.z * 1.4 + frame.time * 2.2;
        let wx = cos(w_phase) * 0.045;
        let wz = sin(w_phase * 0.85) * 0.045;
        let n_water = perf_safe_normalize(vec3<f32>(wx, 1.0, wz));

        let ndotv = clamp(dot(n_water, view_dir), 0.0, 1.0);
        let fresnel = 0.05 + 0.70 * pow(max(1.0 - ndotv, 1e-4), 4.0);
        let base_water = vec3<f32>(0.10, 0.34, 0.44) * input.tint.rgb * (0.35 + 0.65 * day);
        let sky_tint = mix(vec3<f32>(0.08, 0.12, 0.22), frame.sky_color * 0.75, day);

        let half_vec = perf_safe_normalize(light_dir + view_dir);
        let spec = pow(max(dot(n_water, half_vec), 1e-4), 120.0) * 0.85 * shadow_vis * (1.0 - frame.rain * 0.75);
        let water_col = min(mix(base_water, sky_tint, fresnel) + vec3<f32>(1.0, 0.96, 0.88) * spec, vec3<f32>(0.95));

        return Surface(vec4<f32>(max(water_col, vec3<f32>(0.0)), clamp(mix(0.58, 0.88, fresnel), 0.55, 0.90)));
    }

    let n_lit = perf_safe_normalize(input.normal);
    let raw_albedo = max(input.albedo.rgb * input.tint.rgb, vec3<f32>(0.0));
    let base_albedo = raw_albedo / (vec3<f32>(1.0) + max(raw_albedo - vec3<f32>(0.82), vec3<f32>(0.0)) * 2.5);

    let sky_light = input.light.y;
    let block_light = input.light.x;
    let ndotl = max(dot(n_lit, light_dir), 0.0);

    let sky_masked_shadow = mix(1.0, shadow_vis, smoothstep(0.15, 0.65, sky_light));
    let shadow_factor = max(sky_masked_shadow, 0.22);

    let sun_tint = mix(vec3<f32>(0.24, 0.30, 0.48), vec3<f32>(1.02, 0.98, 0.90), day);
    let direct = sun_tint * ndotl * shadow_factor * sky_light * (1.0 - frame.rain * 0.55);

    let hemi = mix(0.30, 0.48, n_lit.y * 0.5 + 0.5);
    let sky_fill = frame.sky_color * 0.32;
    let night_fill = vec3<f32>(0.09, 0.12, 0.19);
    let ambient = mix(night_fill, sky_fill + vec3<f32>(0.16), day) * (0.35 + 0.65 * sky_light) * hemi * 1.80;

    let torch_curve = block_light * block_light;
    let torch_light = vec3<f32>(1.10, 0.70, 0.35) * torch_curve + input.colored_light * 0.80;

    let diffuse_lit = base_albedo * (ambient + direct + torch_light);
    let capped_diffuse = min(diffuse_lit / (vec3<f32>(1.0) + diffuse_lit * 0.35), vec3<f32>(0.95));

    let emissive_boost = raw_albedo * input.emission * 1.85;
    let lit = capped_diffuse + emissive_boost;

    return Surface(vec4<f32>(max(lit, vec3<f32>(0.0)), input.albedo.a));
}
