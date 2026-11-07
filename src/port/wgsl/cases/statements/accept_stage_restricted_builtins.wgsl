// expect: accept
@group(0) @binding(0) var t: texture_2d<f32>;
@group(0) @binding(1) var s: sampler;
fn sample_it(p: vec2f) -> vec4f { return textureSample(t, s, p); }
fn kill() { discard; }
fn unused_sample() -> vec4f { return textureSample(t, s, vec2f()); }
fn lod(p: vec2f) -> vec4f { return textureSampleLevel(t, s, p, 0.0); }
@fragment fn fs(@builtin(position) p: vec4f) -> @location(0) vec4f {
  let a = sample_it(p.xy) + fwidth(p);
  if (a.x > 1.0) { kill(); }
  return a;
}
@vertex fn vs() -> @builtin(position) vec4f { return lod(vec2f()); }
@compute @workgroup_size(1) fn cs() { let a = lod(vec2f()); let b = textureLoad(t, vec2i(0), 0); }
