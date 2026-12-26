fn vp_load_opaque(uv: vec2<f32>) -> vec3<f32> {
    let size = vec2<f32>(textureDimensions(opaque_color));
    let texel = vec2<i32>(clamp(uv * size, vec2<f32>(0.0), size - vec2<f32>(1.0)));
    return textureLoad(opaque_color, texel, 0).rgb;
}

fn vp_sample_shadow(world_rel: vec3<f32>) -> f32 {
    if (frame.has_shadow == 0u) {
        return 1.0;
    }
    let sh = shadow_position(world_rel);
    let in_bounds = all(sh.xy >= vec2<f32>(0.002)) && all(sh.xy <= vec2<f32>(0.998)) && (sh.z > 0.0) && (sh.z < 1.0);
    if (!in_bounds) {
        return 1.0;
    }

    let texel = 1.0 / max(frame.shadow_resolution, 256.0);
    let spread = texel * 1.4;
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

fn vp_apply_labpbr_normal(input: MaterialInput, n_geom: vec3<f32>) -> vec3<f32> {
    if (!block_pbr_maps() || input.displaced > 0.5) {
        return n_geom;
    }
    let nm = block_normal_map(input.uv);
    let xy = nm.xy * 2.0 - vec2<f32>(1.0);
    let z = sqrt(max(1.0 - clamp(dot(xy, xy), 0.0, 1.0), 1e-4));
    let t = vp_safe_normalize(input.tangent.xyz);
    let b = cross(n_geom, t) * input.tangent.w;
    return vp_safe_normalize(t * xy.x + b * xy.y + n_geom * z);
}

fn material(input: MaterialInput) -> Surface {
    let world_pos = input.position + frame.camera_position;
    let view_dir = vp_safe_normalize(-input.position);
    let light_dir = vp_safe_normalize(frame.light_direction);
    let sun_dir = vp_safe_normalize(frame.sun_direction);
    let day_factor = clamp(sun_dir.y * 2.6 + 0.25, 0.0, 1.0);
    let sunset = clamp(1.0 - abs(sun_dir.y) * 4.5, 0.0, 1.0) * (1.0 - frame.rain * 0.75);

    let shadow_vis = vp_sample_shadow(input.position);

    let is_lava = (input.fluid != 0u) && (input.emission >= 0.1);
    let is_water = (input.fluid != 0u) && !is_lava;

    let n_geom = vp_safe_normalize(input.normal);
    let n_lit = select(vp_apply_labpbr_normal(input, n_geom), vp_water_normal(world_pos.xz, frame.time), is_water);

    if (is_water) {
        let distort = n_lit.xz * 0.024;
        let refl_uv = clamp(vec2<f32>(input.screen.x, 1.0 - input.screen.y) + distort, vec2<f32>(0.002), vec2<f32>(0.998));
        let refr_uv = clamp(input.screen + distort * 0.55, vec2<f32>(0.002), vec2<f32>(0.998));

        let sky_ref_fallback = mix(vec3<f32>(0.03, 0.05, 0.11), frame.sky_color * 0.95, day_factor);
        var refl_col = sky_ref_fallback;
        if (frame.has_reflection != 0u) {
            refl_col = textureSample(reflection, reflection_sampler, refl_uv).rgb;
        }
        let refr_col = vp_load_opaque(refr_uv);

        let ndotv = clamp(dot(n_lit, view_dir), 0.0, 1.0);
        let fresnel = 0.04 + 0.96 * pow(max(1.0 - ndotv, 1e-4), 4.8);
        let water_absorb = mix(vec3<f32>(0.42, 0.70, 0.82), vec3<f32>(0.18, 0.46, 0.62) * input.tint.rgb, 0.55);
        let under_water = refr_col * water_absorb;

        let half_vec = vp_safe_normalize(light_dir + view_dir);
        let spec = pow(max(dot(n_lit, half_vec), 1e-4), 220.0) * 2.2 * shadow_vis * (1.0 - frame.rain * 0.7);
        let sun_spec_col = mix(vec3<f32>(1.0, 0.62, 0.30), vec3<f32>(1.0, 0.98, 0.92), day_factor);

        let refl_weight = clamp(fresnel * 0.82, 0.05, 0.82);
        let water_lit = mix(under_water, refl_col, refl_weight) + sun_spec_col * spec;
        return Surface(vec4<f32>(max(water_lit, vec3<f32>(0.0)), clamp(mix(0.55, 0.94, fresnel), 0.48, 0.95)));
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

    // Crisp sun-to-shadow contrast: shadowed faces drop direct sun cleanly to 0
    // and rely on cool sky-tinted ambient light.
    let shadow_mask = mix(1.0, shadow_vis, smoothstep(0.18, 0.62, sky_light));
    var sun_col = mix(vec3<f32>(0.22, 0.30, 0.56), vec3<f32>(1.0, 0.96, 0.88), day_factor);
    sun_col = mix(sun_col, vec3<f32>(1.0, 0.64, 0.34), sunset * 0.68);
    let sun_intensity = mix(0.28, 1.85, day_factor) * (1.0 - frame.rain * 0.65);
    let direct = sun_col * (ndotl * shadow_mask * sky_curve * sun_intensity);

    let hemi = mix(0.62, 1.0, n_lit.y * 0.5 + 0.5);
    let sky_ambient = mix(vec3<f32>(0.045, 0.065, 0.12), vec3<f32>(0.24, 0.32, 0.44), day_factor);
    let cave_floor = vec3<f32>(0.025, 0.028, 0.036);
    let ambient = (sky_ambient * (0.12 + 0.88 * sky_curve) * hemi + cave_floor) * pbr_ao;

    let torch_curve = pow(max(block_light, 1e-4), 2.1);
    let colored_sample = block_light_color(input.position);
    let dyn_light = max(input.colored_light, colored_sample.rgb * colored_sample.a);
    let torch_light = vec3<f32>(1.35, 0.78, 0.34) * torch_curve + dyn_light * 0.95;

    let total_emission = max(input.emission, pbr_emit);
    let emissive = raw_albedo * total_emission * 2.4;

    // Output linear HDR; post.wgsl handles ACES filmic tonemapping cleanly.
    let lit = raw_albedo * (ambient + direct + torch_light) + emissive;
    return Surface(vec4<f32>(max(lit, vec3<f32>(0.0)), input.albedo.a));
}
