fn vp_luma(c: vec3<f32>) -> f32 {
    return dot(c, vec3<f32>(0.2126, 0.7152, 0.0722));
}

fn vp_safe_normalize(v: vec3<f32>) -> vec3<f32> {
    let len2 = dot(v, v);
    if (len2 < 1e-8) {
        return vec3<f32>(0.0, 1.0, 0.0);
    }
    return v * inverseSqrt(len2);
}

fn vp_aces(x: vec3<f32>) -> vec3<f32> {
    let v = max(x, vec3<f32>(0.0));
    let a = 2.51;
    let b = 0.03;
    let c = 2.43;
    let d = 0.59;
    let e = 0.14;
    return clamp((v * (a * v + b)) / (v * (c * v + d) + e), vec3<f32>(0.0), vec3<f32>(1.0));
}

fn vp_water_normal(world_xz: vec2<f32>, t: f32) -> vec3<f32> {
    let p1 = dot(world_xz, vec2<f32>(1.7, 1.1)) + t * 2.1;
    let p2 = dot(world_xz, vec2<f32>(-1.3, 2.2)) - t * 1.7;
    let p3 = dot(world_xz, vec2<f32>(2.9, -2.4)) + t * 2.8;
    let dx = cos(p1) * 0.045 - cos(p2) * 0.035 + cos(p3) * 0.022;
    let dz = cos(p1) * 0.030 + cos(p2) * 0.048 - cos(p3) * 0.020;
    return vp_safe_normalize(vec3<f32>(-dx, 1.0, -dz));
}
