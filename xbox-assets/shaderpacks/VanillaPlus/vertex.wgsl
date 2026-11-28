fn vertex(input: VertexInput) -> vec3<f32> {
    let world_pos = input.position + frame.camera_position;
    let dist = length(input.position);
    let fade = 1.0 - smoothstep(48.0, 80.0, dist);
    if (fade <= 0.001) {
        return vec3<f32>(0.0);
    }

    if (input.fluid != 0u) {
        let wave = sin(world_pos.x * 1.6 + frame.time * 2.2) * 0.025
                 + cos(world_pos.z * 1.9 - frame.time * 1.8) * 0.025;
        return vec3<f32>(0.0, wave * fade, 0.0);
    }

    let is_foliage = (input.tint.g > input.tint.r * 1.04) && (input.light.y > 0.35);
    if (is_foliage) {
        let gust = 1.0 + frame.rain * 1.4;
        let phase = world_pos.x * 0.85 + world_pos.z * 0.75 + world_pos.y * 0.4 + frame.time * 2.4 * gust;
        let sway = sin(phase) * 0.032 * input.light.y * fade * gust;
        return vec3<f32>(sway, 0.0, sway * 0.65);
    }

    return vec3<f32>(0.0);
}
