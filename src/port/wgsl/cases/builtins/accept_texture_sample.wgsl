// expect: accept
@group(0) @binding(0) var t: texture_2d<f32>;
@group(0) @binding(1) var s: sampler;
@fragment fn fs() -> @location(0) vec4f {
  let a = textureSample(t, s, vec2f(0));
  let b = textureSample(t, s, vec2(0.5, 0.5), vec2(1, -1));
  let c = textureSample(t, s, vec2f(0), vec2i(7, -8));
  let d = textureSample(t, s, vec2(1, 0));
  return a + b + c + d;
}
