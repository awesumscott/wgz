// expect: reject 6:24 'fwidth' must only be called from uniform control flow
// naga: accept  naga has no uniformity analysis
@group(0) @binding(0) var t: texture_2d<f32>;
@group(0) @binding(1) var s: sampler;
@fragment fn fs(@builtin(position) p: vec4f) -> @location(0) vec4f {
  let b = p.x > 0.0 && fwidth(p.x) > 0.0;
  return vec4f(0);
}
