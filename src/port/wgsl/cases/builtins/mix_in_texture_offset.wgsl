// expect: reject 5:57 built-in function 'mix' is not supported in a const-expression
// tint: accept  naga cannot evaluate this as a constant expression
@group(0) @binding(0) var t: texture_2d<f32>;
@group(0) @binding(1) var s: sampler;
fn f() { let a = textureSample(t, s, vec2f(0), vec2(i32(mix(0.0f, 4.0f, 0.5f)))); }
