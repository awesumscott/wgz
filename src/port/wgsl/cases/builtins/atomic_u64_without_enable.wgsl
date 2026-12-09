// expect: reject 5:19 'atomic<u64>' used without 'wgz_shader_int64_atomics' extension enabled
// naga: accept  naga has 64-bit atomics without a directive
// tint: reject  Tint has no 64-bit integers
enable wgz_shader_int64;
var<workgroup> w: atomic<u64>;
@compute @workgroup_size(1) fn main() {
}
