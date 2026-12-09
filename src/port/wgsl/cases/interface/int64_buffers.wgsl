// expect: accept
// tint: reject  Tint has no 64-bit integers
enable wgz_shader_int64;
struct S { a: u32, b: u64, c: vec2<i64>, d: array<u64, 2>, e: vec3<u64> }
@group(0) @binding(0) var<storage, read_write> s: array<S>;
@group(0) @binding(1) var<storage, read> t: array<u64>;
@group(0) @binding(2) var<uniform> u: array<vec2<i64>, 4>;
@compute @workgroup_size(1) fn main(@builtin(global_invocation_id) id: vec3u) {
  s[id.x].b = t[id.x] + u64(u[1].y);
  s[id.x].e = vec3<u64>(s[id.x].d[0], s[id.x].b, 1lu);
}
