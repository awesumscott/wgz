// expect: accept
@group(0) @binding(0) var t: texture_2d<f32>;
@group(0) @binding(1) var s: sampler;
fn g(x: texture_2d<f32>, y: sampler) -> vec4f { return textureSampleLevel(x, y, vec2f(), 0.0); }
@fragment fn main() { let a = g(t, s); let b = t; let c = s; }
