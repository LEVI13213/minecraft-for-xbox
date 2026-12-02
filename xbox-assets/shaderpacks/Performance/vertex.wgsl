fn perf_wind_dir(dir_xz: vec2<f32>) -> vec2<f32> {
    let len2 = dot(dir_xz, dir_xz);
    if (len2 < 1e-6) {
        return vec2<f32>(0.8, 0.6);
    }
    return dir_xz * inverseSqrt(len2);
}

fn vertex(input: VertexInput) -> vec3<f32> {
    if (input.material != 10u && input.material != 11u) {
        return input.position;
    }

    let dist = length(input.position);
    let fade = 1.0 - smoothstep(48.0, 80.0, dist);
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
        amp = 0.045;
    } else {
        w = clamp(fract(1.0 - input.uv.y), 0.0, 1.0);
        amp = 0.05;
    }

    let weight = w * w;
    if (weight <= 0.0001) {
        return input.position;
    }

    let wind_dir = perf_wind_dir(frame.light_direction.xz);
    let rain_boost = min(1.0 + frame.rain * 0.25, 1.25);
    let final_amp = amp * rain_boost * weight * fade;

    let phase = dot(world_pos.xz, wind_dir) * 1.4 + world_pos.y * 0.6 + frame.time * 2.0;
    let wave = sin(phase);

    let horiz = wind_dir * (wave * final_amp);
    let max_y_off = (1.0 - w) * 0.5;
    let vert = min(abs(wave) * final_amp * 0.2, max_y_off);

    return input.position + vec3<f32>(horiz.x, vert, horiz.y);
}
