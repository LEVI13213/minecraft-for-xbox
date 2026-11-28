fn weather(input: WeatherInput) -> vec4<f32> {
    let tint = select(vec3<f32>(0.68, 0.82, 1.12), vec3<f32>(0.96, 0.98, 1.10), input.snow);
    let light_boost = 0.55 + 0.45 * max(input.light.x, input.light.y);
    return vec4<f32>(input.color.rgb * tint * light_boost, input.color.a * 0.85);
}
