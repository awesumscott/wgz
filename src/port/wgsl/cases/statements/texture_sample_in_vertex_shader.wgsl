// expect: reject 4:56 built-in cannot be used by vertex pipeline stage
@group(0) @binding(0) var t: texture_2d<f32>;
@group(0) @binding(1) var s: sampler;
@vertex fn main() -> @builtin(position) vec4f { return textureSample(t, s, vec2f()); }
