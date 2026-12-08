// expect: accept
enable wgz_binding_arrays;
const n = 3;
@group(0) @binding(0) var t: binding_array<texture_2d<f32>, 4>;
@group(0) @binding(4) var s: sampler;
@group(1) @binding(0) var ti: binding_array<texture_2d<i32>, 2u>;
@group(1) @binding(2) var tu: binding_array<texture_2d<u32>, n>;
fn sampleOne(tex: texture_2d<f32>, uv: vec2f) -> vec4f { return textureSample(tex, s, uv); }
@fragment fn fs(@location(0) @interpolate(flat) i: u32, @location(1) uv: vec2f) -> @location(0) vec4f {
  let first = t[0];
  let size = textureDimensions(t[i], 0);
  let x = sampleOne(t[i], uv) + textureLoad(first, vec2i(0), 0);
  return x + vec4f(textureLoad(ti[i % 2u], vec2i(size), 0)) + vec4f(textureLoad(tu[2], vec2i(0), 0));
}
