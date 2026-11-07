// expect: reject 4:26 built-in cannot be used by compute pipeline stage
@group(0) @binding(0) var t: texture_2d<f32>;
@group(0) @binding(1) var s: sampler;
fn g() -> vec4f { return textureSample(t, s, vec2f()); }
@compute @workgroup_size(1) fn main() { let a = g(); }
