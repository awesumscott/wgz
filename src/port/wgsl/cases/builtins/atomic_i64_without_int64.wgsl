// expect: reject 5:58 'i64' type used without 'wgz_shader_int64' extension enabled
// naga: accept  naga has i64 without a directive
// tint: reject  Tint has no 64-bit integers
enable wgz_shader_int64_atomics;
@group(0) @binding(0) var<storage, read_write> s: atomic<i64>;
@compute @workgroup_size(1) fn main() {
}
