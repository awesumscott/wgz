// expect: accept
@group(0) @binding(0) var t: texture_2d<f32>;
@group(0) @binding(1) var s: sampler;
@group(1) @binding(0) var<uniform> u: vec4f;
fn sq(v: f32) -> f32 { return v * v; }
@fragment fn fs(@location(0) a: f32) -> @location(0) vec4f {
  let k = sq(u.x);
  if (k > 0.0) { return textureSample(t, s, vec2f(sq(a))); }
  return vec4f(0);
}
