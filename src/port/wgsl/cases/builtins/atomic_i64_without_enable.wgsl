// expect: reject 5:51 'atomic<i64>' used without 'wgz_shader_int64_atomics' extension enabled
// naga: accept  naga has 64-bit atomics without a directive
// tint: reject  Tint has no 64-bit integers
enable wgz_shader_int64;
@group(0) @binding(0) var<storage, read_write> s: atomic<i64>;
@compute @workgroup_size(1) fn main() {
}
