// expect: accept
@group(0) @binding(0) var t: texture_2d<f32>;
@group(0) @binding(1) var s: sampler;
@fragment fn fs(@builtin(position) p: vec4f) -> @location(0) vec4f {
  let b = p.x > 0.0 || p.y > 0.0;
  return select(vec4f(0), textureSample(t, s, vec2f(0.5)), b);
}
