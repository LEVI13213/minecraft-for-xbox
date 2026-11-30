// `opaque_color` (group 3 binding 11) is bound as a non-filterable float texture, so it must be
// read with `textureLoad`: pairing it with the filtering `reflection_sampler` is rejected by
// wgpu at pipeline creation ("Non-filterable float textures can't be sampled with a filtering
// sampler"). Nearest texel at the refracted screen position.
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
    let texel = 1.0 / max(frame.shadow_resolution, 256.0);
    let o0 = vec2<f32>(-0.37, -0.79) * texel * 1.5;
    let o1 = vec2<f32>( 0.81, -0.29) * texel * 1.5;
    let o2 = vec2<f32>(-0.68,  0.54) * texel * 1.5;
    let o3 = vec2<f32>( 0.35,  0.84) * texel * 1.5;
    let ref_d = clamp(sh.z - 0.0008, 0.0, 1.0);

    var vis = 0.0;
    vis += textureSampleCompare(shadow_map, shadow_sampler, clamp(sh.xy + o0, vec2<f32>(0.0), vec2<f32>(1.0)), ref_d);
    vis += textureSampleCompare(shadow_map, shadow_sampler, clamp(sh.xy + o1, vec2<f32>(0.0), vec2<f32>(1.0)), ref_d);
    vis += textureSampleCompare(shadow_map, shadow_sampler, clamp(sh.xy + o2, vec2<f32>(0.0), vec2<f32>(1.0)), ref_d);
    vis += textureSampleCompare(shadow_map, shadow_sampler, clamp(sh.xy + o3, vec2<f32>(0.0), vec2<f32>(1.0)), ref_d);
    vis *= 0.25;

    let in_bounds = all(sh.xy >= vec2<f32>(0.002)) && all(sh.xy <= vec2<f32>(0.998)) && (sh.z > 0.0) && (sh.z < 1.0);
    return select(1.0, vis, in_bounds);
}

fn material(input: MaterialInput) -> Surface {
    let world_pos = input.position + frame.camera_position;
    let view_dir = vp_safe_normalize(-input.position);
    let light_dir = vp_safe_normalize(frame.light_direction);
    let sun_dir = vp_safe_normalize(frame.sun_direction);
    let day_factor = clamp(sun_dir.y * 2.5 + 0.35, 0.0, 1.0);

    let shadow_vis = vp_sample_shadow(input.position);

    let is_lava = (input.fluid != 0u) && (input.emission >= 0.1);
    let is_water = (input.fluid != 0u) && !is_lava;

    let n_geom = vp_safe_normalize(input.normal);
    let n = select(n_geom, vp_water_normal(world_pos.xz, frame.time), is_water);

    let distort = n.xz * 0.035;
    let refl_uv = clamp(vec2<f32>(input.screen.x, 1.0 - input.screen.y) + distort, vec2<f32>(0.002), vec2<f32>(0.998));
    let refr_uv = clamp(input.screen + distort * 0.65, vec2<f32>(0.002), vec2<f32>(0.998));
    var refl_col = mix(frame.fog_color, frame.sky_color, 0.65);
    if (frame.has_reflection != 0u) {
        refl_col = textureSample(reflection, reflection_sampler, refl_uv).rgb;
    }
    let refr_col = vp_load_opaque(refr_uv);

    var base_albedo = input.albedo.rgb * input.tint.rgb;
    var out_alpha = input.albedo.a;

    if (is_water) {
        let ndotv = clamp(dot(n, view_dir), 0.0, 1.0);
        let fresnel = 0.04 + 0.96 * pow(max(1.0 - ndotv, 0.0001), 4.5);
        let water_tint = vec3<f32>(0.10, 0.34, 0.42) * input.tint.rgb;
        let under_water = refr_col * mix(vec3<f32>(0.85, 0.95, 0.96), water_tint * 2.1, 0.55);

        let half_vec = vp_safe_normalize(light_dir + view_dir);
        let spec = pow(max(dot(n, half_vec), 0.0), 160.0) * 1.35 * shadow_vis * (1.0 - frame.rain * 0.7);
        let sun_spec_col = mix(vec3<f32>(1.0, 0.62, 0.32), vec3<f32>(1.0, 0.98, 0.92), day_factor);

        let water_lit = mix(under_water, refl_col, clamp(fresnel * 0.9, 0.08, 0.92)) + sun_spec_col * spec;
        return Surface(vec4<f32>(max(water_lit, vec3<f32>(0.0)), clamp(mix(0.52, 0.94, fresnel), 0.45, 0.95)));
    }

    let sky_light = input.light.y;
    let block_light = input.light.x;
    let ndotl = max(dot(n, light_dir), 0.0);
    let direct_shadow = mix(1.0, shadow_vis, smoothstep(0.15, 0.65, sky_light));
    let sun_tint = mix(vec3<f32>(0.24, 0.30, 0.48), mix(vec3<f32>(1.08, 0.72, 0.48), vec3<f32>(1.06, 1.02, 0.95), day_factor), day_factor);
    let direct = sun_tint * ndotl * direct_shadow * sky_light * (1.0 - frame.rain * 0.55);

    let hemi = mix(0.22, 0.42, n.y * 0.5 + 0.5);
    let ambient = mix(vec3<f32>(0.10, 0.13, 0.20), frame.sky_color * 0.48 + vec3<f32>(0.18), day_factor) * (0.35 + 0.65 * sky_light) * hemi * 2.0;

    let torch_curve = pow(max(block_light, 0.0001), 1.65);
    let torch_light = vec3<f32>(1.15, 0.72, 0.36) * torch_curve + input.colored_light * 0.85;

    let emissive_boost = base_albedo * input.emission * 1.45;
    let lit = base_albedo * (ambient + direct + torch_light) + emissive_boost;

    return Surface(vec4<f32>(max(lit, vec3<f32>(0.0)), out_alpha));
}
