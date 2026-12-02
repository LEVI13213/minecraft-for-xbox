fn fy_load_opaque(uv: vec2<f32>) -> vec3<f32> {
    let size = vec2<f32>(textureDimensions(opaque_color));
    let texel = vec2<i32>(clamp(uv * size, vec2<f32>(0.0), size - vec2<f32>(1.0)));
    return textureLoad(opaque_color, texel, 0).rgb;
}

fn fy_sample_shadow(world_rel: vec3<f32>) -> f32 {
    if (frame.has_shadow == 0u) {
        return 1.0;
    }
    let sh = shadow_position(world_rel);
    let in_bounds = all(sh.xy >= vec2<f32>(0.002)) && all(sh.xy <= vec2<f32>(0.998)) && (sh.z > 0.0) && (sh.z < 1.0);
    if (!in_bounds) {
        return 1.0;
    }

    let texel = 1.0 / max(frame.shadow_resolution, 256.0);
    let spread = texel * 1.55;
    let ref_d = clamp(sh.z - 0.0008, 0.0, 1.0);

    let o0 = vec2<f32>(-0.37, -0.79) * spread;
    let o1 = vec2<f32>( 0.81, -0.29) * spread;
    let o2 = vec2<f32>(-0.68,  0.54) * spread;
    let o3 = vec2<f32>( 0.35,  0.84) * spread;
    let o4 = vec2<f32>(-0.88, -0.14) * spread;
    let o5 = vec2<f32>( 0.16, -0.92) * spread;

    var vis = 0.0;
    vis += textureSampleCompare(shadow_map, shadow_sampler, clamp(sh.xy + o0, vec2<f32>(0.0), vec2<f32>(1.0)), ref_d);
    vis += textureSampleCompare(shadow_map, shadow_sampler, clamp(sh.xy + o1, vec2<f32>(0.0), vec2<f32>(1.0)), ref_d);
    vis += textureSampleCompare(shadow_map, shadow_sampler, clamp(sh.xy + o2, vec2<f32>(0.0), vec2<f32>(1.0)), ref_d);
    vis += textureSampleCompare(shadow_map, shadow_sampler, clamp(sh.xy + o3, vec2<f32>(0.0), vec2<f32>(1.0)), ref_d);
    vis += textureSampleCompare(shadow_map, shadow_sampler, clamp(sh.xy + o4, vec2<f32>(0.0), vec2<f32>(1.0)), ref_d);
    vis += textureSampleCompare(shadow_map, shadow_sampler, clamp(sh.xy + o5, vec2<f32>(0.0), vec2<f32>(1.0)), ref_d);
    vis *= (1.0 / 6.0);

    let max_dist = max(frame.shadow_distance, 32.0);
    let dist_fade = smoothstep(max_dist * 0.78, max_dist * 0.98, length(world_rel.xz));
    return mix(vis, 1.0, dist_fade);
}

fn fy_apply_labpbr_normal(input: MaterialInput, n_geom: vec3<f32>) -> vec3<f32> {
    if (!block_pbr_maps() || input.displaced > 0.5) {
        return n_geom;
    }
    let nm = block_normal_map(input.uv);
    let xy = nm.xy * 2.0 - vec2<f32>(1.0);
    let z = sqrt(max(1.0 - clamp(dot(xy, xy), 0.0, 1.0), 1e-4));
    let t = fn_safe_normalize(input.tangent.xyz);
    let b = cross(n_geom, t) * input.tangent.w;
    return fn_safe_normalize(t * xy.x + b * xy.y + n_geom * z);
}

fn material(input: MaterialInput) -> Surface {
    let world_pos = input.position + frame.camera_position;
    let view_dir = fn_safe_normalize(-input.position);
    let light_dir = fn_safe_normalize(frame.light_direction);
    let sun_dir = fn_safe_normalize(frame.sun_direction);
    let day_factor = clamp(sun_dir.y * 2.4 + 0.35, 0.0, 1.0);
    let twilight = clamp(1.0 - abs(sun_dir.y) * 4.2, 0.0, 1.0);

    let shadow_vis = fy_sample_shadow(input.position);

    let is_lava = (input.fluid != 0u) && (input.emission >= 0.1);
    let is_water = (input.fluid != 0u) && !is_lava;

    let n_geom = fn_safe_normalize(input.normal);
    let n_lit = select(fy_apply_labpbr_normal(input, n_geom), fn_water_normal(world_pos.xz, frame.time), is_water);

    if (is_water) {
        let distort = n_lit.xz * 0.038;
        let refl_uv = clamp(vec2<f32>(input.screen.x, 1.0 - input.screen.y) + distort, vec2<f32>(0.002), vec2<f32>(0.998));
        let refr_uv = clamp(input.screen + distort * 0.70, vec2<f32>(0.002), vec2<f32>(0.998));

        var refl_col = mix(vec3<f32>(0.10, 0.12, 0.28), frame.sky_color * 0.85, day_factor);
        if (frame.has_reflection != 0u) {
            refl_col = textureSample(reflection, reflection_sampler, refl_uv).rgb;
        }
        let refr_col = fy_load_opaque(refr_uv);

        let caust = fn_caustics(world_pos.xz + n_lit.xz * 0.35, frame.time);
        let caust_light = caust * shadow_vis * (0.25 + 0.75 * day_factor) * (1.0 - frame.rain * 0.7);
        let emerald_tint = mix(vec3<f32>(0.05, 0.34, 0.36), vec3<f32>(0.08, 0.52, 0.46), clamp(caust * 0.6 + day_factor * 0.4, 0.0, 1.0)) * input.tint.rgb;
        let under_water = refr_col * mix(vec3<f32>(0.78, 0.94, 0.92), emerald_tint * 2.25, 0.62) + vec3<f32>(0.14, 0.46, 0.42) * caust_light * 0.38;

        let ndotv = clamp(dot(n_lit, view_dir), 0.0, 1.0);
        let fresnel = 0.04 + 0.96 * pow(max(1.0 - ndotv, 1e-4), 4.2);

        let half_vec = fn_safe_normalize(light_dir + view_dir);
        let spec_main = pow(max(dot(n_lit, half_vec), 1e-4), 180.0) * 1.25;
        let glint_noise = fn_noise2(world_pos.xz * 6.5 + vec2<f32>(frame.time * 1.4, -frame.time * 1.1));
        let sparkle = pow(max(dot(n_lit, half_vec), 1e-4), 48.0) * smoothstep(0.76, 0.96, glint_noise) * 0.75;
        let sun_spec_col = mix(vec3<f32>(1.0, 0.56, 0.24), vec3<f32>(1.0, 0.96, 0.86), day_factor);
        let total_spec = sun_spec_col * (spec_main + sparkle) * shadow_vis * (1.0 - frame.rain * 0.72);

        let refl_weight = clamp(fresnel * 0.74, 0.06, 0.74);
        let water_lit = mix(under_water, refl_col, refl_weight) + total_spec;
        let water_safe = min(max(water_lit, vec3<f32>(0.0)), vec3<f32>(0.95));
        return Surface(vec4<f32>(water_safe, clamp(mix(0.56, 0.94, fresnel), 0.50, 0.95)));
    }

    var pbr_ao = 1.0;
    var pbr_emit = 0.0;
    if (block_pbr_maps()) {
        pbr_ao = block_normal_map(input.uv).b;
        let spec_s = block_specular_map(input.uv).a;
        pbr_emit = select(0.0, spec_s, spec_s < (254.5 / 255.0));
    }

    // Albedo-Rolloff schützt Schnee, Quarz, Sand und Birke vor Überbelichtung
    let raw_albedo = max(input.albedo.rgb * input.tint.rgb, vec3<f32>(0.0));
    let base_albedo = raw_albedo / (vec3<f32>(1.0) + max(raw_albedo - vec3<f32>(0.82), vec3<f32>(0.0)) * 2.5);

    let sky_light = input.light.y;
    let block_light = input.light.x;
    let ndotl = max(dot(n_lit, light_dir), 0.0);

    let sky_masked_shadow = mix(1.0, shadow_vis, smoothstep(0.15, 0.65, sky_light));
    let shadow_factor = max(sky_masked_shadow, 0.22);

    var sun_tint = mix(vec3<f32>(0.22, 0.28, 0.52), vec3<f32>(1.02, 0.96, 0.86), day_factor);
    sun_tint = mix(sun_tint, vec3<f32>(1.06, 0.66, 0.36), twilight * 0.55);
    let direct = sun_tint * ndotl * shadow_factor * sky_light * (1.0 - frame.rain * 0.55);

    // Tiefviolettes Schatten-Fülllicht kombiniert mit Himmelslicht
    let hemi = mix(0.28, 0.48, n_lit.y * 0.5 + 0.5);
    let deep_violet_fill = vec3<f32>(0.16, 0.11, 0.28);
    let sky_fill = mix(deep_violet_fill, frame.sky_color * 0.28 + deep_violet_fill * 0.55, day_factor);
    let shadow_violet_boost = mix(1.26, 1.0, shadow_factor);
    let ambient = sky_fill * (0.35 + 0.65 * sky_light) * hemi * 1.82 * pbr_ao * shadow_violet_boost;

    let torch_curve = pow(max(block_light, 1e-4), 1.60);
    let colored_sample = block_light_color(input.position);
    let dyn_light = max(input.colored_light, colored_sample.rgb * colored_sample.a);
    let torch_light = vec3<f32>(1.14, 0.66, 0.30) * torch_curve + dyn_light * 0.90;

    let total_emission = max(input.emission, pbr_emit);
    let diffuse_lit = base_albedo * (ambient + direct + torch_light);
    let rolled_diffuse = vec3<f32>(1.0) - exp(-max(diffuse_lit, vec3<f32>(0.0)) * 2.60);
    let capped_diffuse = min(rolled_diffuse, vec3<f32>(0.95));

    let emissive_boost = raw_albedo * total_emission * 1.95;
    let lit = capped_diffuse + emissive_boost;

    return Surface(vec4<f32>(max(lit, vec3<f32>(0.0)), input.albedo.a));
}
