// `opaque_color` (group 3 binding 11) is bound as a non-filterable float texture: read it with
// `textureLoad`, never with the filtering `reflection_sampler` (wgpu rejects that pair at
// pipeline creation). Nearest texel at the refracted screen position.
fn fn_load_opaque(uv: vec2<f32>) -> vec3<f32> {
    let size = vec2<f32>(textureDimensions(opaque_color));
    let texel = vec2<i32>(clamp(uv * size, vec2<f32>(0.0), size - vec2<f32>(1.0)));
    return textureLoad(opaque_color, texel, 0).rgb;
}

fn fn_sample_colored_shadow(world_rel: vec3<f32>) -> vec3<f32> {
    if (frame.has_shadow == 0u) {
        return vec3<f32>(1.0);
    }
    let sh = shadow_position(world_rel);
    let texel = 1.0 / max(frame.shadow_resolution, 256.0);
    let ref_d = clamp(sh.z - 0.0008, 0.0, 1.0);

    let o0 = vec2<f32>(-0.42, -0.74) * texel * 1.7;
    let o1 = vec2<f32>( 0.78, -0.34) * texel * 1.7;
    let o2 = vec2<f32>(-0.62,  0.60) * texel * 1.7;
    let o3 = vec2<f32>( 0.38,  0.80) * texel * 1.7;

    let uv0 = clamp(sh.xy + o0, vec2<f32>(0.0), vec2<f32>(1.0));
    let uv1 = clamp(sh.xy + o1, vec2<f32>(0.0), vec2<f32>(1.0));
    let uv2 = clamp(sh.xy + o2, vec2<f32>(0.0), vec2<f32>(1.0));
    let uv3 = clamp(sh.xy + o3, vec2<f32>(0.0), vec2<f32>(1.0));

    var opaque_vis = 0.0;
    opaque_vis += textureSampleCompare(shadow_map, shadow_sampler, uv0, ref_d);
    opaque_vis += textureSampleCompare(shadow_map, shadow_sampler, uv1, ref_d);
    opaque_vis += textureSampleCompare(shadow_map, shadow_sampler, uv2, ref_d);
    opaque_vis += textureSampleCompare(shadow_map, shadow_sampler, uv3, ref_d);
    opaque_vis *= 0.25;

    let trans_vis = textureSampleCompare(shadow_map_translucent, shadow_sampler, clamp(sh.xy, vec2<f32>(0.0), vec2<f32>(1.0)), ref_d);
    let trans_col = textureSample(shadow_color, reflection_sampler, clamp(sh.xy, vec2<f32>(0.0), vec2<f32>(1.0))).rgb;
    let stained = mix(trans_col * 1.35, vec3<f32>(1.0), trans_vis);

    let in_bounds = all(sh.xy >= vec2<f32>(0.002)) && all(sh.xy <= vec2<f32>(0.998)) && (sh.z > 0.0) && (sh.z < 1.0);
    return select(vec3<f32>(1.0), opaque_vis * stained, in_bounds);
}

fn material(input: MaterialInput) -> Surface {
    let world_pos = input.position + frame.camera_position;
    let view_dir = fn_safe_normalize(-input.position);
    let light_dir = fn_safe_normalize(frame.light_direction);
    let sun_dir = fn_safe_normalize(frame.sun_direction);
    let day_t = clamp(sun_dir.y * 2.4 + 0.35, 0.0, 1.0);

    let shadow_rgb = fn_sample_colored_shadow(input.position);

    let is_lava = (input.fluid != 0u) && (input.emission >= 0.1);
    let is_water = (input.fluid != 0u) && !is_lava;

    let n_geom = fn_safe_normalize(input.normal);
    let n = select(n_geom, fn_water_normal(world_pos.xz, frame.time), is_water);

    let distort = n.xz * 0.045;
    let refl_uv = clamp(vec2<f32>(input.screen.x, 1.0 - input.screen.y) + distort, vec2<f32>(0.002), vec2<f32>(0.998));
    let refr_uv = clamp(input.screen + distort * 0.75, vec2<f32>(0.002), vec2<f32>(0.998));
    var refl_col = mix(vec3<f32>(0.18, 0.34, 0.62), frame.sky_color * 1.15, day_t);
    if (frame.has_reflection != 0u) {
        refl_col = textureSample(reflection, reflection_sampler, refl_uv).rgb;
    }
    let refr_col = fn_load_opaque(refr_uv);

    if (is_water) {
        let ndotv = clamp(dot(n, view_dir), 0.0, 1.0);
        let fresnel = 0.05 + 0.95 * pow(max(1.0 - ndotv, 0.0001), 3.8);
        let caustic = fn_caustics(world_pos.xz, frame.time) * input.light.y * fn_luma(shadow_rgb) * 0.48;
        let turquoise = vec3<f32>(0.08, 0.56, 0.62) * input.tint.rgb;
        let bed = refr_col * mix(vec3<f32>(0.88, 1.02, 1.04), turquoise * 1.85, 0.52) + vec3<f32>(0.45, 0.92, 0.98) * caustic;

        let half_vec = fn_safe_normalize(light_dir + view_dir);
        let spec = pow(max(dot(n, half_vec), 0.0), 128.0) * 1.65 * (1.0 - frame.rain * 0.75);
        let water_col = mix(bed, refl_col * 1.08, clamp(fresnel * 0.92, 0.12, 0.94)) + vec3<f32>(1.12, 0.96, 0.78) * spec * shadow_rgb;
        return Surface(vec4<f32>(max(water_col, vec3<f32>(0.0)), clamp(mix(0.48, 0.94, fresnel), 0.42, 0.95)));
    }

    let base_albedo = input.albedo.rgb * input.tint.rgb;
    let sky_light = input.light.y;
    let block_light = input.light.x;
    let ndotl = max(dot(n, light_dir), 0.0);

    let direct_shadow = mix(vec3<f32>(1.0), shadow_rgb, smoothstep(0.12, 0.60, sky_light));
    let sun_col = mix(vec3<f32>(0.32, 0.42, 0.78), mix(vec3<f32>(1.24, 0.74, 0.42), vec3<f32>(1.14, 1.05, 0.92), day_t), day_t);
    let direct = sun_col * ndotl * direct_shadow * sky_light * (1.0 - frame.rain * 0.5);

    let shadow_fill = mix(vec3<f32>(0.11, 0.13, 0.28), vec3<f32>(0.34, 0.42, 0.68), day_t);
    let hemi = mix(0.65, 1.15, n.y * 0.5 + 0.5);
    let ambient = shadow_fill * (0.35 + 0.65 * sky_light) * hemi;

    let submerged = select(0.0, 1.0, (world_pos.y < frame.water_plane) && (frame.water_plane > -60.0) && (sky_light > 0.25));
    let sub_caustic = fn_caustics(world_pos.xz, frame.time) * submerged * sky_light * 0.35 * vec3<f32>(0.35, 0.85, 0.95);

    let torch = vec3<f32>(1.32, 0.74, 0.30) * pow(max(block_light, 0.0001), 1.55) + input.colored_light * 1.05;
    let emissive = base_albedo * input.emission * 1.75;

    var lit = base_albedo * (ambient + direct + torch + sub_caustic) + emissive;
    lit = fn_vibrance(lit, 0.18);

    return Surface(vec4<f32>(max(lit, vec3<f32>(0.0)), input.albedo.a));
}
