fn vp_bloom_extract(col: vec3<f32>) -> vec3<f32> {
    let peak = max(col.r, max(col.g, col.b));
    let excess = max(peak - 1.05, 0.0);
    if (excess <= 0.0) {
        return vec3<f32>(0.0);
    }
    let scale = min(excess / max(peak, 1e-4), 1.0);
    return min(col * scale, vec3<f32>(3.0));
}

fn vp_post_aces(x: vec3<f32>) -> vec3<f32> {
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
    let texel = (3.5 * scale_1080) / res;

    // 8-tap ring for selective bloom (9 texture reads total)
    let o0 = vec2<f32>( 1.0,  0.0) * texel;
    let o1 = vec2<f32>(-1.0,  0.0) * texel;
    let o2 = vec2<f32>( 0.0,  1.0) * texel;
    let o3 = vec2<f32>( 0.0, -1.0) * texel;
    let o4 = vec2<f32>( 0.7071,  0.7071) * texel * 1.45;
    let o5 = vec2<f32>(-0.7071,  0.7071) * texel * 1.45;
    let o6 = vec2<f32>( 0.7071, -0.7071) * texel * 1.45;
    let o7 = vec2<f32>(-0.7071, -0.7071) * texel * 1.45;

    var bloom = vp_bloom_extract(base) * 0.24;
    bloom += vp_bloom_extract(textureSample(scene_color, linear_sampler, clamp(uv + o0, vec2<f32>(0.0), vec2<f32>(1.0))).rgb) * 0.12;
    bloom += vp_bloom_extract(textureSample(scene_color, linear_sampler, clamp(uv + o1, vec2<f32>(0.0), vec2<f32>(1.0))).rgb) * 0.12;
    bloom += vp_bloom_extract(textureSample(scene_color, linear_sampler, clamp(uv + o2, vec2<f32>(0.0), vec2<f32>(1.0))).rgb) * 0.12;
    bloom += vp_bloom_extract(textureSample(scene_color, linear_sampler, clamp(uv + o3, vec2<f32>(0.0), vec2<f32>(1.0))).rgb) * 0.12;
    bloom += vp_bloom_extract(textureSample(scene_color, linear_sampler, clamp(uv + o4, vec2<f32>(0.0), vec2<f32>(1.0))).rgb) * 0.07;
    bloom += vp_bloom_extract(textureSample(scene_color, linear_sampler, clamp(uv + o5, vec2<f32>(0.0), vec2<f32>(1.0))).rgb) * 0.07;
    bloom += vp_bloom_extract(textureSample(scene_color, linear_sampler, clamp(uv + o6, vec2<f32>(0.0), vec2<f32>(1.0))).rgb) * 0.07;
    bloom += vp_bloom_extract(textureSample(scene_color, linear_sampler, clamp(uv + o7, vec2<f32>(0.0), vec2<f32>(1.0))).rgb) * 0.07;

    let combined = max(base, vec3<f32>(0.0)) + bloom * 0.20;
    var mapped = vp_post_aces(combined * 1.12);

    // Subtle saturation lift so grass, water, and sky stay crisp under ACES.
    let luma = dot(mapped, vec3<f32>(0.2126, 0.7152, 0.0722));
    mapped = clamp(mix(vec3<f32>(luma), mapped, 1.08), vec3<f32>(0.0), vec3<f32>(1.0));

    return vec4<f32>(mapped, 1.0);
}
