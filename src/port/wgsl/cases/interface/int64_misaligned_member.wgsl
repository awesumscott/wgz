// expect: reject 5:19 alignment must be a multiple of '8' bytes
// naga: reject  naga checks an @align against the member's type
// tint: reject  Tint has no 64-bit integers
enable wgz_shader_int64;
struct S { @align(4) a: u64 }
@group(0) @binding(0) var<storage, read_write> s: S;
@compute @workgroup_size(1) fn main() { s.a = 1lu; }
