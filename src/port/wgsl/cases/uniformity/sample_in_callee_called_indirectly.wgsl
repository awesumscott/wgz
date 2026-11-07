// expect: reject 5:26 'textureSample' must only be called from uniform control flow
// naga: accept  naga has no uniformity analysis
@group(0) @binding(0) var t: texture_2d<f32>;
@group(0) @binding(1) var s: sampler;
fn g() -> vec4f { return textureSample(t, s, vec2f(0.5)); }
fn h() -> vec4f { return g(); }
@fragment fn fs(@location(0) a: f32) -> @location(0) vec4f {
  if (a > 0.0) { return h(); }
  return vec4f(0);
}
