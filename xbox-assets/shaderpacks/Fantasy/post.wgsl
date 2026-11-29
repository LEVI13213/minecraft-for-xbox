fn post(input: PostInput) -> vec4<f32> {
    let texel = 1.0 / max(frame.resolution, vec2<f32>(1.0));
    let c0 = input.color.rgb;

    let b0 = textureSample(scene_color, linear_sampler, clamp(input.uv + vec2<f32>( 2.2,  1.2) * texel, vec2<f32>(0.001), vec2<f32>(0.999))).rgb;
    let b1 = textureSample(scene_color, linear_sampler, clamp(input.uv + vec2<f32>(-2.2,  1.2) * texel, vec2<f32>(0.001), vec2<f32>(0.999))).rgb;
    let b2 = textureSample(scene_color, linear_sampler, clamp(input.uv + vec2<f32>( 1.2, -2.2) * texel, vec2<f32>(0.001), vec2<f32>(0.999))).rgb;
    let b3 = textureSample(scene_color, linear_sampler, clamp(input.uv + vec2<f32>(-1.2, -2.2) * texel, vec2<f32>(0.001), vec2<f32>(0.999))).rgb;

    let glow = (b0 + b1 + b2 + b3) * 0.25;
    let bloom = max(glow - vec3<f32>(0.65), vec3<f32>(0.0)) * 0.34;

    var col = c0 + bloom;
    col = col / (vec3<f32>(1.0) + col * 0.22);
    col = fn_vibrance(col, 0.16);

    let centered = input.uv * 2.0 - vec2<f32>(1.0);
    let vig = 1.0 - dot(centered, centered) * 0.11;
    col *= clamp(vig, 0.82, 1.0);

    // Alpha 1: the post output is the frame; a sky pixel's input alpha must not darken it.
    return vec4<f32>(clamp(col, vec3<f32>(0.0), vec3<f32>(1.0)), 1.0);
}
