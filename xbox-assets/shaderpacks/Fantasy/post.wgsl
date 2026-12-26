fn fy_bloom_extract(col: vec3<f32>) -> vec3<f32> {
    let peak = max(col.r, max(col.g, col.b));
    let excess = max(peak - 1.02, 0.0);
    if (excess <= 0.0) {
        return vec3<f32>(0.0);
    }
    let scale = min(excess / max(peak, 1e-4), 1.0);
    return min(col * scale, vec3<f32>(3.0));
}

fn fy_aces(x: vec3<f32>) -> vec3<f32> {
    let a = 2.51;
    let b = 0.03;
    let c = 2.43;
    let d = 0.59;
    let e = 0.14;
    let v = max(x, vec3<f32>(0.0));
    return clamp((v * (a * v + b)) / (v * (c * v + d) + e), vec3<f32>(0.0), vec3<f32>(1.0));
}

fn post(input: PostInput) -> vec4<f32> {
    let uv = input.uv;
    let base = textureSample(scene_color, linear_sampler, uv).rgb;

    let res = max(frame.resolution, vec2<f32>(1.0));
    let scale_1080 = res.y / 1080.0;
    let texel = (3.8 * scale_1080) / res;

    // 8-tap selective bloom ring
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

    // Subtle additive god-rays when the sun is low in the Overworld
    let sun_dir = fn_safe_normalize(frame.sun_direction);
    let low_sun_mask = smoothstep(-0.08, 0.03, sun_dir.y) * (1.0 - smoothstep(0.16, 0.34, sun_dir.y)) * (1.0 - frame.rain * 0.85);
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
            let ray_strength = clamp((accum / 6.0) * radial_falloff * low_sun_mask * 0.14, 0.0, 0.10);
            let ray_tint = mix(vec3<f32>(1.0, 0.58, 0.24), vec3<f32>(1.0, 0.84, 0.52), clamp(sun_dir.y * 3.5, 0.0, 1.0));
            god_rays = ray_tint * ray_strength;
        }
    }

    var col = max(base, vec3<f32>(0.0)) + bloom * 0.26 + god_rays;

    // Gentle vignette only — no muddy shadow lift or magenta midtone wash.
    let vig_coord = (uv - vec2<f32>(0.5)) * vec2<f32>(1.28, 1.0);
    let vig = 1.0 - smoothstep(0.54, 1.32, length(vig_coord)) * 0.12;
    col *= vig;

    var mapped = fy_aces(col * 1.15);
    let luma = dot(mapped, vec3<f32>(0.2126, 0.7152, 0.0722));
    mapped = clamp(mix(vec3<f32>(luma), mapped, 1.14), vec3<f32>(0.0), vec3<f32>(1.0));

    return vec4<f32>(mapped, 1.0);
}
