// expect: accept
diagnostic(off, derivative_uniformity);
requires readonly_and_readwrite_storage_textures;
const_assert 1 < 2;
struct S {
  @align(16) @size(32) a: vec4f,
  b: f32,
}
@group(0) @binding(0) var<uniform> u: S;
@must_use fn pure(x: f32) -> f32 { return x * 2.0; }
@fragment fn fs(@location(0) @interpolate(flat) i: u32, @builtin(position) p: vec4f) -> @location(0) vec4f {
  return vec4f(pure(f32(i)), u.b, p.x, 1.0);
}
