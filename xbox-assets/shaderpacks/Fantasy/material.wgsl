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
    let spread = texel * 1.45;
    let ref_d = clamp(sh.z - 0.0007, 0.0, 1.0);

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
    let day_factor = clamp(sun_dir.y * 2.6 + 0.25, 0.0, 1.0);
    let twilight = clamp(1.0 - abs(sun_dir.y) * 4.2, 0.0, 1.0) * (1.0 - frame.rain * 0.75);

    let shadow_vis = fy_sample_shadow(input.position);

    let is_lava = (input.fluid != 0u) && (input.emission >= 0.1);
    let is_water = (input.fluid != 0u) && !is_lava;

    let n_geom = fn_safe_normalize(input.normal);
    let n_lit = select(fy_apply_labpbr_normal(input, n_geom), fn_water_normal(world_pos.xz, frame.time), is_water);

    if (is_water) {
        let distort = n_lit.xz * 0.026;
        let refl_uv = clamp(vec2<f32>(input.screen.x, 1.0 - input.screen.y) + distort, vec2<f32>(0.002), vec2<f32>(0.998));
        let refr_uv = clamp(input.screen + distort * 0.58, vec2<f32>(0.002), vec2<f32>(0.998));

        var refl_col = mix(vec3<f32>(0.04, 0.07, 0.16), frame.sky_color * 0.95, day_factor);
        if (frame.has_reflection != 0u) {
            refl_col = textureSample(reflection, reflection_sampler, refl_uv).rgb;
        }
        let refr_col = fy_load_opaque(refr_uv);

        let caust = fn_caustics(world_pos.xz + n_lit.xz * 0.30, frame.time);
        let caust_light = caust * shadow_vis * (0.2 + 0.8 * day_factor) * (1.0 - frame.rain * 0.7);
        let teal_absorb = mix(vec3<f32>(0.34, 0.72, 0.78), vec3<f32>(0.12, 0.50, 0.56) * input.tint.rgb, 0.55);
        let under_water = refr_col * teal_absorb + vec3<f32>(0.10, 0.42, 0.44) * caust_light * 0.35;

        let ndotv = clamp(dot(n_lit, view_dir), 0.0, 1.0);
        let fresnel = 0.04 + 0.96 * pow(max(1.0 - ndotv, 1e-4), 4.6);

        let half_vec = fn_safe_normalize(light_dir + view_dir);
        let spec_main = pow(max(dot(n_lit, half_vec), 1e-4), 210.0) * 2.4;
        let glint_noise = fn_noise2(world_pos.xz * 6.5 + vec2<f32>(frame.time * 1.3, -frame.time * 1.0));
        let sparkle = pow(max(dot(n_lit, half_vec), 1e-4), 56.0) * smoothstep(0.78, 0.97, glint_noise) * 0.9;
        let sun_spec_col = mix(vec3<f32>(1.0, 0.58, 0.26), vec3<f32>(1.0, 0.96, 0.86), day_factor);
        let total_spec = sun_spec_col * (spec_main + sparkle) * shadow_vis * (1.0 - frame.rain * 0.72);

        let refl_weight = clamp(fresnel * 0.80, 0.06, 0.80);
        let water_lit = mix(under_water, refl_col, refl_weight) + total_spec;
        return Surface(vec4<f32>(max(water_lit, vec3<f32>(0.0)), clamp(mix(0.56, 0.94, fresnel), 0.50, 0.95)));
    }

    var pbr_ao = 1.0;
    var pbr_emit = 0.0;
    if (block_pbr_maps()) {
        pbr_ao = block_normal_map(input.uv).b;
        let spec_s = block_specular_map(input.uv).a;
        pbr_emit = select(0.0, spec_s, spec_s < (254.5 / 255.0));
    }

    let raw_albedo = max(input.albedo.rgb * input.tint.rgb, vec3<f32>(0.0));
    let sky_light = input.light.y;
    let block_light = input.light.x;
    let sky_curve = sky_light * sky_light;
    let ndotl = max(dot(n_lit, light_dir), 0.0);

    // Dramatic warm golden-hour sunlight vs. cool slate-blue shadows (no muddy purple wash!).
    let shadow_mask = mix(1.0, shadow_vis, smoothstep(0.18, 0.62, sky_light));
    var sun_col = mix(vec3<f32>(0.22, 0.30, 0.58), vec3<f32>(1.04, 0.94, 0.78), day_factor);
    sun_col = mix(sun_col, vec3<f32>(1.10, 0.58, 0.28), twilight * 0.78);
    let sun_intensity = mix(0.32, 2.05, day_factor) * (1.0 - frame.rain * 0.65);
    let direct = sun_col * (ndotl * shadow_mask * sky_curve * sun_intensity);

    let hemi = mix(0.60, 1.0, n_lit.y * 0.5 + 0.5);
    let cool_day_fill = vec3<f32>(0.22, 0.30, 0.46);
    let cool_night_fill = vec3<f32>(0.04, 0.06, 0.13);
    let sky_fill = mix(cool_night_fill, cool_day_fill, day_factor);
    let cave_floor = vec3<f32>(0.022, 0.024, 0.032);
    let ambient = (sky_fill * (0.10 + 0.90 * sky_curve) * hemi + cave_floor) * pbr_ao;

    let torch_curve = pow(max(block_light, 1e-4), 2.0);
    let colored_sample = block_light_color(input.position);
    let dyn_light = max(input.colored_light, colored_sample.rgb * colored_sample.a);
    let torch_light = vec3<f32>(1.45, 0.76, 0.28) * torch_curve + dyn_light * 1.05;

    let total_emission = max(input.emission, pbr_emit);
    let emissive = raw_albedo * total_emission * 2.6;

    // Output linear HDR; post.wgsl handles god rays, bloom, and ACES filmic tonemapping.
    let lit = raw_albedo * (ambient + direct + torch_light) + emissive;
    return Surface(vec4<f32>(max(lit, vec3<f32>(0.0)), input.albedo.a));
}
