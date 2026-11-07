// expect: reject 4:18 no matching call to 'textureSample(sampler, texture_2d<f32>, vec2<f32>)'
@group(0) @binding(0) var t: texture_2d<f32>;
@group(0) @binding(1) var s: sampler;
fn f() { let a = textureSample(s, t, vec2f(0)); }
