fn fy_bloom_extract(col: vec3<f32>) -> vec3<f32> {
    let peak = max(col.r, max(col.g, col.b));
    let excess = max(peak - 1.0, 0.0);
    if (excess <= 0.0) {
        return vec3<f32>(0.0);
    }
    let scale = min(excess / max(peak, 1e-4), 1.0);
    return min(col * scale, vec3<f32>(3.0));
}

fn fy_tonemap_knee(col: vec3<f32>) -> vec3<f32> {
    let x = max(col, vec3<f32>(0.0));
    let peak = max(x.r, max(x.g, x.b));
    let knee = 0.86;
    if (peak <= knee) {
        return x;
    }
    let ceiling = 0.95;
    let span = ceiling - knee;
    let over = peak - knee;
    let mapped_peak = knee + span * (1.0 - exp(-over / span));
    return x * (mapped_peak / max(peak, 1e-4));
}

fn post(input: PostInput) -> vec4<f32> {
    let uv = input.uv;
    let base = textureSample(scene_color, linear_sampler, uv).rgb;

    let res = max(frame.resolution, vec2<f32>(1.0));
    let scale_1080 = res.y / 1080.0;
    let texel = (3.8 * scale_1080) / res;

    // Stufe 1a: Selektiver Bloom (8-Tap-Ring)
    let b0 = vec2<f32>( 1.0,  0.0) * texel;
    let b1 = vec2<f32>(-1.0,  0.0) * texel;
    let b2 = vec2<f32>( 0.0,  1.0) * texel;
    let b3 = vec2<f32>( 0.0, -1.0) * texel;
    let b4 = vec2<f32>( 0.7071,  0.7071) * texel * 1.45;
    let b5 = vec2<f32>(-0.7071,  0.7071) * texel * 1.45;
    let b6 = vec2<f32>( 0.7071, -0.7071) * texel * 1.45;
    let b7 = vec2<f32>(-0.7071, -0.7071) * texel * 1.45;

    var bloom = fy_bloom_extract(base) * 0.24;
    bloom += fy_bloom_extract(textureSample(scene_color, linear_sampler, clamp(uv + b0, vec2<f32>(0.0), vec2<f32>(1.0))).rgb) * 0.12;
    bloom += fy_bloom_extract(textureSample(scene_color, linear_sampler, clamp(uv + b1, vec2<f32>(0.0), vec2<f32>(1.0))).rgb) * 0.12;
    bloom += fy_bloom_extract(textureSample(scene_color, linear_sampler, clamp(uv + b2, vec2<f32>(0.0), vec2<f32>(1.0))).rgb) * 0.12;
    bloom += fy_bloom_extract(textureSample(scene_color, linear_sampler, clamp(uv + b3, vec2<f32>(0.0), vec2<f32>(1.0))).rgb) * 0.12;
    bloom += fy_bloom_extract(textureSample(scene_color, linear_sampler, clamp(uv + b4, vec2<f32>(0.0), vec2<f32>(1.0))).rgb) * 0.07;
    bloom += fy_bloom_extract(textureSample(scene_color, linear_sampler, clamp(uv + b5, vec2<f32>(0.0), vec2<f32>(1.0))).rgb) * 0.07;
    bloom += fy_bloom_extract(textureSample(scene_color, linear_sampler, clamp(uv + b6, vec2<f32>(0.0), vec2<f32>(1.0))).rgb) * 0.07;
    bloom += fy_bloom_extract(textureSample(scene_color, linear_sampler, clamp(uv + b7, vec2<f32>(0.0), vec2<f32>(1.0))).rgb) * 0.07;

    // Stufe 1b: Additiver God-Ray-Schleier (<= 0.08) nur bei tiefer Sonne in der Overworld
    let sun_dir = fn_safe_normalize(frame.sun_direction);
    let low_sun_mask = smoothstep(-0.08, 0.03, sun_dir.y) * (1.0 - smoothstep(0.14, 0.28, sun_dir.y)) * (1.0 - frame.rain * 0.85);
    var god_rays = vec3<f32>(0.0);

    if (frame.dimension == 0 && low_sun_mask > 0.005) {
        let sun_view = (frame.view * vec4<f32>(sun_dir, 0.0)).xyz;
        if (sun_view.z < -0.05) {
            let sun_clip = frame.projection * vec4<f32>(sun_view, 1.0);
            let sun_ndc = sun_clip.xy / max(abs(sun_clip.w), 1e-4);
            let sun_uv = vec2<f32>(sun_ndc.x * 0.5 + 0.5, 0.5 - sun_ndc.y * 0.5);

            let delta = (uv - sun_uv) * (0.45 / 6.0);
            var ray_uv = uv;
            var accum = 0.0;
            for (var i = 0; i < 6; i = i + 1) {
                ray_uv -= delta;
                let clamped_uv = clamp(ray_uv, vec2<f32>(0.001), vec2<f32>(0.999));
                let d = depth_at(clamped_uv);
                let sky_open = smoothstep(0.9975, 0.9995, d);
                accum += sky_open * (1.0 - f32(i) * 0.12);
            }
            let radial_falloff = 1.0 - smoothstep(0.08, 0.85, length(uv - sun_uv));
            let ray_strength = clamp((accum / 6.0) * radial_falloff * low_sun_mask * 0.11, 0.0, 0.08);
            let ray_tint = mix(vec3<f32>(1.0, 0.56, 0.24), vec3<f32>(1.0, 0.82, 0.48), clamp(sun_dir.y * 4.0, 0.0, 1.0));
            god_rays = min(ray_tint * ray_strength, vec3<f32>(0.08));
        }
    }

    var col = max(base, vec3<f32>(0.0)) + bloom * 0.30 + god_rays;

    // Stufe 2: Kinolook-Grading (Warm-Lift in Schatten, Magenta im Abendrot, leichte Vignette)
    let luma = dot(col, vec3<f32>(0.2126, 0.7152, 0.0722));
    let shadow_mask = pow(max(1.0 - clamp(luma * 2.4, 0.0, 1.0), 1e-4), 2.0);
    col += vec3<f32>(0.022, 0.012, 0.004) * shadow_mask;

    let twilight = clamp(1.0 - abs(sun_dir.y) * 4.2, 0.0, 1.0) * select(0.0, 1.0, frame.dimension == 0);
    let mid_mask = smoothstep(0.08, 0.45, luma) * (1.0 - smoothstep(0.45, 0.85, luma));
    col = mix(col, col * vec3<f32>(1.04, 0.96, 1.05) + vec3<f32>(0.018, 0.003, 0.022) * mid_mask, twilight * 0.65);

    let vig_coord = (uv - vec2<f32>(0.5)) * vec2<f32>(1.30, 1.0);
    let vig = 1.0 - smoothstep(0.48, 1.28, length(vig_coord)) * 0.14;
    col *= vig;

    let mapped = fy_tonemap_knee(col);
    return vec4<f32>(clamp(mapped, vec3<f32>(0.0), vec3<f32>(1.0)), 1.0);
}
