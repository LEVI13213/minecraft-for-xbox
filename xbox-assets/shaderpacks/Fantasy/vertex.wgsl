fn vertex(input: VertexInput) -> vec3<f32> {
    if (input.material != 10u && input.material != 11u) {
        return input.position;
    }

    let dist = length(input.position);
    let fade = 1.0 - smoothstep(52.0, 88.0, dist);
    if (fade <= 0.001) {
        return input.position;
    }

    let world_pos = input.position + frame.camera_position;
    let block_y = fract(world_pos.y);

    var w = 0.0;
    var amp = 0.0;
    if (input.material == 10u) {
        if ((block_y < 0.02) || (block_y > 0.98)) {
            return input.position;
        }
        w = clamp(block_y, 0.0, 1.0);
        amp = 0.065;
    } else {
        w = clamp(fract(1.0 - input.uv.y), 0.0, 1.0);
        amp = 0.095;
    }

    let weight = w * w;
    if (weight <= 0.0001) {
        return input.position;
    }

    let wind_dir = fn_safe_normalize2(frame.light_direction.xz);
    let rain_boost = min(1.0 + frame.rain * 0.38, 1.38);
    let final_amp = amp * rain_boost * weight * fade;

    let phase1 = dot(world_pos.xz, wind_dir) * 1.35 + world_pos.y * 0.55 + frame.time * 2.05;
    let phase2 = dot(world_pos.xz, vec2<f32>(-wind_dir.y, wind_dir.x)) * 2.55 - frame.time * 1.55;
    let wave = sin(phase1) * 0.65 + cos(phase2) * 0.35;

    let horiz = wind_dir * (wave * final_amp);
    let max_y_off = (1.0 - w) * 0.5;
    let vert = min(abs(wave) * final_amp * 0.25, max_y_off);

    return input.position + vec3<f32>(horiz.x, vert, horiz.y);
}
