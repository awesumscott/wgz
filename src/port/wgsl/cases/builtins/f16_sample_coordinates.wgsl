// expect: reject 6:34 no matching call to 'textureSampleLevel(texture_2d<f32>, sampler, vec2<f16>, abstract-float)'
// tint: reject  the oracle device lacks shader-f16
enable f16;
@group(0) @binding(0) var t: texture_2d<f32>;
@group(0) @binding(1) var s: sampler;
fn f(c: vec2h) -> vec4f { return textureSampleLevel(t, s, c, 0.0); }
