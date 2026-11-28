fn fn_luma(c: vec3<f32>) -> f32 {
    return dot(c, vec3<f32>(0.2126, 0.7152, 0.0722));
}

fn fn_safe_normalize(v: vec3<f32>) -> vec3<f32> {
    let len2 = dot(v, v);
    if (len2 < 1e-8) {
        return vec3<f32>(0.0, 1.0, 0.0);
    }
    return v * inverseSqrt(len2);
}

fn fn_vibrance(col: vec3<f32>, amount: f32) -> vec3<f32> {
    let l = fn_luma(col);
    let mx = max(col.r, max(col.g, col.b));
    let mn = min(col.r, min(col.g, col.b));
    let sat = mx - mn;
    let boost = 1.0 + amount * (1.0 - clamp(sat, 0.0, 1.0));
    return mix(vec3<f32>(l), col, boost);
}

fn fn_caustics(xz: vec2<f32>, t: f32) -> f32 {
    let a = sin(xz.x * 2.4 + t * 1.9) + cos(xz.y * 2.1 - t * 1.6);
    let b = sin((xz.x + xz.y) * 1.8 - t * 2.3) + cos((xz.x - xz.y) * 2.6 + t * 1.4);
    let ridge = 1.0 - abs(a * 0.25 + b * 0.25);
    return pow(clamp(ridge, 0.0, 1.0), 4.0);
}

fn fn_water_normal(xz: vec2<f32>, t: f32) -> vec3<f32> {
    let w1 = dot(xz, vec2<f32>(2.1, 1.4)) + t * 2.5;
    let w2 = dot(xz, vec2<f32>(-1.8, 2.5)) - t * 2.1;
    let w3 = dot(xz, vec2<f32>(3.4, -3.1)) + t * 3.2;
    let dx = cos(w1) * 0.060 - cos(w2) * 0.048 + cos(w3) * 0.028;
    let dz = cos(w1) * 0.042 + cos(w2) * 0.062 - cos(w3) * 0.026;
    return fn_safe_normalize(vec3<f32>(-dx, 1.0, -dz));
}
