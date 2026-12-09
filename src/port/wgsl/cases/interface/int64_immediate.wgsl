// expect: unsupported 64-bit integer in the immediate address space
// naga: reject  naga knows var<immediate> but not `requires immediate_address_space`
// tint: reject  Tint has no 64-bit integers
enable wgz_shader_int64;
requires immediate_address_space;
struct P { a: vec2f, b: u64 }
var<immediate> p: P;
@compute @workgroup_size(1) fn main() { let x = p.b; }
