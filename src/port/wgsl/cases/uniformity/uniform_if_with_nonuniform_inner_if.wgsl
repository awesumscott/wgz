// expect: accept
@group(0) @binding(0) var t: texture_2d<f32>;
@group(0) @binding(1) var s: sampler;
@group(1) @binding(0) var<uniform> u: vec4f;
@fragment fn fs(@location(0) a: f32) -> @location(0) vec4f {
  var r = vec4f(0);
  if (u.x > 0.0) {
    if (a > 0.0) { r = vec4f(1); }
    r += textureSample(t, s, vec2f(0.5));
  }
  return r;
}
