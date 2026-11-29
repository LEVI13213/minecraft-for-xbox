fn post(input: PostInput) -> vec4<f32> {
    let texel = 1.0 / max(frame.resolution, vec2<f32>(1.0));
    let c0 = input.color.rgb;

    let b0 = textureSample(scene_color, linear_sampler, clamp(input.uv + vec2<f32>( 1.5,  1.5) * texel, vec2<f32>(0.001), vec2<f32>(0.999))).rgb;
    let b1 = textureSample(scene_color, linear_sampler, clamp(input.uv + vec2<f32>(-1.5,  1.5) * texel, vec2<f32>(0.001), vec2<f32>(0.999))).rgb;
    let b2 = textureSample(scene_color, linear_sampler, clamp(input.uv + vec2<f32>( 1.5, -1.5) * texel, vec2<f32>(0.001), vec2<f32>(0.999))).rgb;
    let b3 = textureSample(scene_color, linear_sampler, clamp(input.uv + vec2<f32>(-1.5, -1.5) * texel, vec2<f32>(0.001), vec2<f32>(0.999))).rgb;

    let blur = (b0 + b1 + b2 + b3) * 0.25;
    let bright = max(blur - vec3<f32>(0.78), vec3<f32>(0.0));
    var graded = c0 + bright * 0.22;

    graded = vp_aces(graded * 1.06);
    let l = vp_luma(graded);
    graded = mix(vec3<f32>(l), graded, 1.07);

    // Alpha 1: the post output is the frame; a sky pixel's input alpha must not darken it.
    return vec4<f32>(clamp(graded, vec3<f32>(0.0), vec3<f32>(1.0)), 1.0);
}
