// expect: accept
// run pick(true, 1.0, 2.0) = 1.0
// run pick(false, 1.0, 2.0) = 2.0
// run vpick(true, (1.0, 2.0), (3.0, 4.0)) = (1.0, 2.0)
// run vpick(false, (1.0, 2.0), (3.0, 4.0)) = (3.0, 4.0)
// run vmix((0.0, 0.0, 0.0), (10.0, 20.0, 30.0), 0.5) = (5.0, 10.0, 15.0)
// run sw((1.0, 2.0, 3.0, 4.0)) = (3.0, 2.0, 1.0)
// run vs((2.0, 4.0), 8.0) = (12.0, 30.0)
fn pick(c: bool, a: f32, b: f32) -> f32 { return select(b, a, c); }
fn vpick(c: bool, a: vec2f, b: vec2f) -> vec2f { return select(b, a, c); }
fn vmix(a: vec3f, b: vec3f, t: f32) -> vec3f { return mix(a, b, t); }
fn sw(a: vec4f) -> vec3f { return a.zyx; }
fn vs(v: vec2f, s: f32) -> vec2f { return v * s - s / v; }
