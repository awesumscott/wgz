// expect: reject 7:27 'textureSample' must only be called from uniform control flow
// naga: accept  naga has no uniformity analysis
@group(0) @binding(0) var t: texture_2d<f32>;
@group(0) @binding(1) var s: sampler;
struct In { @builtin(position) pos: vec4f, @location(0) a: f32 }
@fragment fn fs(i: In) -> @location(0) vec4f {
  if (i.a > 0.0) { return textureSample(t, s, vec2f(0.5)); }
  return vec4f(0);
}
