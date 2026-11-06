// expect: accept
struct VOut {
  @builtin(position) pos: vec4f,
  @location(0) uv: vec2f,
}
@group(0) @binding(0) var tex: texture_2d<f32>;
@group(0) @binding(1) var smp: sampler;
@vertex fn vs(@builtin(vertex_index) i: u32) -> VOut {
  var o: VOut;
  o.pos = vec4f(f32(i) * 0.5, 0.0, 0.0, 1.0);
  o.uv = vec2f(0.5, 0.5);
  return o;
}
@fragment fn fs(v: VOut) -> @location(0) vec4f {
  return textureSample(tex, smp, v.uv);
}
