fn material(input: MaterialInput) -> Surface {
    let base = input.albedo.rgb * input.tint.rgb;
    let ndotl = max(dot(input.normal, frame.light_direction), 0.0);
    let sky_l = input.light.y;
    let block_l = input.light.x;

    let is_lava = (input.fluid != 0u) && (input.emission >= 0.1);
    let is_water = (input.fluid != 0u) && !is_lava;

    if (is_water) {
        let inv_dist = inverseSqrt(max(dot(input.position, input.position), 1e-6));
        let view_dir = -input.position * inv_dist;
        let ndotv = clamp(dot(input.normal, view_dir), 0.0, 1.0);
        let fresnel = 0.06 + 0.94 * pow(max(1.0 - ndotv, 0.0001), 4.0);

        let world_xz = input.position.xz + frame.camera_position.xz;
        let shimmer = sin(world_xz.x * 2.2 + frame.time * 2.4) * cos(world_xz.y * 2.2 - frame.time * 2.0) * 0.06;

        // Safe normalize: the sum can be ~0 when light and view oppose; normalize(0) is NaN.
        let hv = frame.light_direction + view_dir + vec3<f32>(shimmer, 0.0, -shimmer);
        let hl2 = dot(hv, hv);
        let half_v = select(vec3<f32>(0.0, 1.0, 0.0), hv * inverseSqrt(max(hl2, 1e-8)), hl2 > 1e-8);
        let spec = pow(max(dot(input.normal, half_v), 0.0), 96.0) * 0.95 * sky_l;

        let water_body = mix(base * (0.45 + 0.55 * sky_l), frame.sky_color * 0.92, fresnel * 0.75);
        let col = water_body + vec3<f32>(1.0, 0.96, 0.88) * spec;
        return Surface(vec4<f32>(max(col, vec3<f32>(0.0)), clamp(mix(0.58, 0.92, fresnel), 0.55, 0.94)));
    }

    let hemi = 0.72 + 0.28 * input.normal.y;
    let direct = (0.35 + 0.65 * ndotl) * sky_l * (1.0 - frame.rain * 0.4);
    let torch = vec3<f32>(1.12, 0.74, 0.38) * (block_l * block_l) + input.colored_light * 0.85;
    let ambient = mix(vec3<f32>(0.14, 0.16, 0.22), vec3<f32>(0.36, 0.40, 0.46), sky_l) * hemi;

    var lit = base * (ambient + direct + torch) + base * input.emission * 1.35;
    lit = (lit * (2.2 * lit + 0.08)) / (lit * (2.1 * lit + 0.55) + 0.08);

    return Surface(vec4<f32>(clamp(lit, vec3<f32>(0.0), vec3<f32>(1.0)), input.albedo.a));
}
