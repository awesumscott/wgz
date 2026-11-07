// expect: accept
@group(0) @binding(0) var t: texture_2d<f32>;
@group(0) @binding(1) var s: sampler;
@group(1) @binding(0) var<uniform> u: vec4f;
fn g(v: f32) -> vec4f { return textureSample(t, s, vec2f(v)); }
@fragment fn fs(@location(0) a: f32) -> @location(0) vec4f {
  if (u.x > 0.0) { return g(a); }
  return g(0.5);
}
