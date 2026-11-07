// expect: reject 6:25 'textureSample' must only be called from uniform control flow
// naga: accept  naga has no uniformity analysis
@group(0) @binding(0) var t: texture_2d<f32>;
@group(0) @binding(1) var s: sampler;
@fragment fn fs(@builtin(sample_index) si: u32) -> @location(0) vec4f {
  if (si > 0u) { return textureSample(t, s, vec2f(0.5)); }
  return vec4f(0);
}
