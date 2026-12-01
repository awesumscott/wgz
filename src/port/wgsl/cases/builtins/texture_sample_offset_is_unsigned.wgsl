// expect: reject 4:18 no matching call to 'textureSample(texture_2d<f32>, sampler, vec2<f32>, vec2<u32>)'
@group(0) @binding(0) var t: texture_2d<f32>;
@group(0) @binding(1) var s: sampler;
fn f() { let a = textureSample(t, s, vec2f(0), vec2u(1, 1)); }
