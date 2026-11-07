// expect: reject 7:27 'textureSample' must only be called from uniform control flow
// naga: accept  naga has no uniformity analysis
@group(0) @binding(0) var t: texture_2d<f32>;
@group(0) @binding(1) var s: sampler;
@fragment fn fs() -> @location(0) vec4f {
  let c = textureSample(t, s, vec2f(0.5));
  if (c.x > 0.0) { return textureSample(t, s, vec2f(0.5)); }
  return vec4f(0);
}
