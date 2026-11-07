// expect: reject 8:27 'textureSample' must only be called from uniform control flow
// naga: accept  naga has no uniformity analysis
@group(0) @binding(0) var t: texture_2d<f32>;
@group(0) @binding(1) var s: sampler;
@group(1) @binding(1) var<storage, read_write> rw: array<f32>;
fn g() -> f32 { return rw[0]; }
@fragment fn fs() -> @location(0) vec4f {
  if (g() > 0.0) { return textureSample(t, s, vec2f(0.5)); }
  return vec4f(0);
}
