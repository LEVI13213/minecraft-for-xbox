fn fn_safe_normalize(v: vec3<f32>) -> vec3<f32> {
    let len2 = dot(v, v);
    if (len2 < 1e-8) {
        return vec3<f32>(0.0, 1.0, 0.0);
    }
    return v * inverseSqrt(len2);
}

fn fn_safe_normalize2(v: vec2<f32>) -> vec2<f32> {
    let len2 = dot(v, v);
    if (len2 < 1e-6) {
        return vec2<f32>(0.8, 0.6);
    }
    return v * inverseSqrt(len2);
}

fn fn_hash21(p: vec2<f32>) -> f32 {
    var p3 = fract(vec3<f32>(p.x, p.y, p.x) * 0.1031);
    p3 += dot(p3, p3.yzx + vec3<f32>(33.33));
    return fract((p3.x + p3.y) * p3.z);
}

fn fn_noise2(p: vec2<f32>) -> f32 {
    let i = floor(p);
    let f = fract(p);
    let u = f * f * (vec2<f32>(3.0) - 2.0 * f);
    let a = fn_hash21(i);
    let b = fn_hash21(i + vec2<f32>(1.0, 0.0));
    let c = fn_hash21(i + vec2<f32>(0.0, 1.0));
    let d = fn_hash21(i + vec2<f32>(1.0, 1.0));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

fn fn_fbm(p: vec2<f32>) -> f32 {
    var v = 0.0;
    var a = 0.5;
    var q = p;
    for (var i = 0; i < 3; i = i + 1) {
        v += a * fn_noise2(q);
        q = q * 2.03 + vec2<f32>(17.1, 31.7);
        a *= 0.5;
    }
    return v;
}

fn fn_water_normal(xz: vec2<f32>, t: f32) -> vec3<f32> {
    let e = 0.08;
    let p0 = xz * 1.45 + vec2<f32>(t * 0.55, -t * 0.42);
    let p1 = xz * 2.85 + vec2<f32>(-t * 0.68, t * 0.51);
    let h_c = fn_noise2(p0) * 0.65 + fn_noise2(p1) * 0.35;
    let h_x = fn_noise2(p0 + vec2<f32>(e, 0.0)) * 0.65 + fn_noise2(p1 + vec2<f32>(e, 0.0)) * 0.35;
    let h_z = fn_noise2(p0 + vec2<f32>(0.0, e)) * 0.65 + fn_noise2(p1 + vec2<f32>(0.0, e)) * 0.35;
    let dx = (h_x - h_c) / e;
    let dz = (h_z - h_c) / e;
    return fn_safe_normalize(vec3<f32>(-dx * 0.14, 1.0, -dz * 0.14));
}

fn fn_caustics(xz: vec2<f32>, t: f32) -> f32 {
    let p1 = xz * 1.65 + vec2<f32>(t * 0.45, t * 0.32);
    let p2 = xz * 2.15 + vec2<f32>(-t * 0.38, t * 0.52);
    let c1 = abs(fn_noise2(p1) - 0.5);
    let c2 = abs(fn_noise2(p2) - 0.5);
    let net = 1.0 - smoothstep(0.0, 0.16, min(c1, c2));
    return net * net;
}
