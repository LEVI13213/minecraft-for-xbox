fn sky(input: SkyInput) -> vec4<f32> {
    let len2 = dot(input.direction, input.direction);
    let dir = select(vec3<f32>(0.0, 1.0, 0.0), input.direction * inverseSqrt(max(len2, 1e-8)), len2 > 1e-8);
    let sun_dot = max(dot(dir, frame.sun_direction), 0.0);
    let horizon = pow(1.0 - clamp(abs(dir.y), 0.0, 1.0), 3.0);

    var col = mix(input.color.rgb, frame.fog_color, horizon * 0.38);
    col += vec3<f32>(1.0, 0.88, 0.72) * pow(max(sun_dot, 0.0001), 24.0) * 0.28 * (1.0 - frame.rain * 0.8);

    return vec4<f32>(max(col, vec3<f32>(0.0)), input.color.a);
}
