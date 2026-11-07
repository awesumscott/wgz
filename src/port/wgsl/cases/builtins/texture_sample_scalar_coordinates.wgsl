// expect: reject 4:18 no matching call to 'textureSample(texture_2d<f32>, sampler, abstract-float)'
@group(0) @binding(0) var t: texture_2d<f32>;
@group(0) @binding(1) var s: sampler;
fn f() { let a = textureSample(t, s, 0.5); }
