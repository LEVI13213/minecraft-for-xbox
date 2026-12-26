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

    let vis = textureSampleCompare(shadow_map, shadow_sampler, sh.xy, clamp(sh.z - 0.0007, 0.0, 1.0));
    let max_dist = max(frame.shadow_distance, 32.0);
    let dist_fade = smoothstep(max_dist * 0.75, max_dist * 0.98, length(world_rel.xz));
    return mix(vis, 1.0, dist_fade);
}

fn perf_aces(x: vec3<f32>) -> vec3<f32> {
    let a = 2.51;
    let b = 0.03;
    let c = 2.43;
    let d = 0.59;
    let e = 0.14;
    let v = max(x, vec3<f32>(0.0));
    return clamp((v * (a * v + b)) / (v * (c * v + d) + e), vec3<f32>(0.0), vec3<f32>(1.0));
}

fn material(input: MaterialInput) -> Surface {
    let world_pos = input.position + frame.camera_position;
    let view_dir = perf_safe_normalize(-input.position);
    let light_dir = perf_safe_normalize(frame.light_direction);
    let sun_dir = perf_safe_normalize(frame.sun_direction);
    let day = clamp(sun_dir.y * 2.6 + 0.25, 0.0, 1.0);

    let shadow_vis = perf_sample_shadow(input.position);

    let is_lava = (input.fluid != 0u) && (input.emission >= 0.1);
    let is_water = (input.fluid != 0u) && !is_lava;

    if (is_water) {
        let w_phase = world_pos.x * 1.9 + world_pos.z * 1.4 + frame.time * 2.2;
        let wx = cos(w_phase) * 0.04;
        let wz = sin(w_phase * 0.85) * 0.04;
        let n_water = perf_safe_normalize(vec3<f32>(wx, 1.0, wz));

        let ndotv = clamp(dot(n_water, view_dir), 0.0, 1.0);
        let fresnel = 0.05 + 0.72 * pow(max(1.0 - ndotv, 1e-4), 4.2);
        let base_water = vec3<f32>(0.08, 0.30, 0.44) * input.tint.rgb * (0.28 + 0.72 * day);
        let sky_tint = mix(vec3<f32>(0.05, 0.09, 0.18), frame.sky_color * 0.85, day);

        let half_vec = perf_safe_normalize(light_dir + view_dir);
        let spec = pow(max(dot(n_water, half_vec), 1e-4), 160.0) * 1.4 * shadow_vis * (1.0 - frame.rain * 0.75);
        let water_col = perf_aces((mix(base_water, sky_tint, fresnel) + vec3<f32>(1.0, 0.96, 0.88) * spec) * 1.15);

        return Surface(vec4<f32>(water_col, clamp(mix(0.58, 0.90, fresnel), 0.52, 0.92)));
    }

    let n_lit = perf_safe_normalize(input.normal);
    let raw_albedo = max(input.albedo.rgb * input.tint.rgb, vec3<f32>(0.0));

    let sky_light = input.light.y;
    let block_light = input.light.x;
    let sky_curve = sky_light * sky_light;
    let ndotl = max(dot(n_lit, light_dir), 0.0);

    let shadow_mask = mix(1.0, shadow_vis, smoothstep(0.18, 0.62, sky_light));
    let sun_col = mix(vec3<f32>(0.22, 0.30, 0.54), vec3<f32>(1.02, 0.97, 0.89), day);
    let direct = sun_col * (ndotl * shadow_mask * sky_curve * mix(0.28, 1.85, day) * (1.0 - frame.rain * 0.6));

    let hemi = mix(0.62, 1.0, n_lit.y * 0.5 + 0.5);
    let sky_amb = mix(vec3<f32>(0.045, 0.065, 0.12), vec3<f32>(0.24, 0.32, 0.44), day);
    let ambient = sky_amb * (0.12 + 0.88 * sky_curve) * hemi + vec3<f32>(0.025, 0.028, 0.036);

    let torch_curve = block_light * block_light;
    let torch_light = vec3<f32>(1.30, 0.76, 0.34) * torch_curve + input.colored_light * 0.90;

    let lit = raw_albedo * (ambient + direct + torch_light) + raw_albedo * input.emission * 2.2;
    let mapped = perf_aces(lit * 1.12);
    let luma = dot(mapped, vec3<f32>(0.2126, 0.7152, 0.0722));
    return Surface(vec4<f32>(clamp(mix(vec3<f32>(luma), mapped, 1.08), vec3<f32>(0.0), vec3<f32>(1.0)), input.albedo.a));
}
