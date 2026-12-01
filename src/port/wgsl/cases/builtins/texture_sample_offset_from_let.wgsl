// expect: reject 4:66 the 'offset' argument of 'textureSample' must be a const-expression
@group(0) @binding(0) var t: texture_2d<f32>;
@group(0) @binding(1) var s: sampler;
fn f() { let o = vec2i(1); let a = textureSample(t, s, vec2f(0), o); }
