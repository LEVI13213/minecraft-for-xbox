fn vertex(input: VertexInput) -> vec3<f32> {
    let world_pos = input.position + frame.camera_position;
    let dist = length(input.position);
    let fade = 1.0 - smoothstep(52.0, 88.0, dist);
    if (fade <= 0.001) {
        return vec3<f32>(0.0);
    }

    if (input.fluid != 0u) {
        let swell = sin(world_pos.x * 1.4 + world_pos.z * 0.9 + frame.time * 2.5) * 0.036
                  + cos(world_pos.z * 1.8 - world_pos.x * 0.7 - frame.time * 2.0) * 0.030;
        return vec3<f32>(0.0, swell * fade, 0.0);
    }

    let is_foliage = (input.tint.g > input.tint.r * 1.03) && (input.light.y > 0.25);
    if (is_foliage) {
        let wind = 1.0 + frame.rain * 1.5;
        let p = world_pos.x * 0.95 + world_pos.z * 0.85 + world_pos.y * 0.5 + frame.time * 2.8 * wind;
        let sx = sin(p) * 0.048 * input.light.y * fade * wind;
        let sz = cos(p * 0.82 + 1.1) * 0.036 * input.light.y * fade * wind;
        return vec3<f32>(sx, abs(sx) * 0.15, sz);
    }

    return vec3<f32>(0.0);
}
