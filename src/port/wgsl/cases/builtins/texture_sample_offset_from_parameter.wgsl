// expect: reject 4:56 the 'offset' argument of 'textureSample' must be a const-expression
@group(0) @binding(0) var t: texture_2d<f32>;
@group(0) @binding(1) var s: sampler;
fn f(o: vec2i) { let a = textureSample(t, s, vec2f(0), o); }
