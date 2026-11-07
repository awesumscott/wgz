// expect: reject 7:26 'textureSample' must only be called from uniform control flow
// naga: accept  naga has no uniformity analysis
@group(0) @binding(0) var t: texture_2d<f32>;
@group(0) @binding(1) var s: sampler;
var<private> pv: f32;
fn unused(v: f32) -> vec4f {
  if (pv > 0.0) { return textureSample(t, s, vec2f(0.5)); }
  return vec4f(0);
}
fn unused2() -> vec4f { return unused(0.0); }
@fragment fn fs() -> @location(0) vec4f { return vec4f(0); }
