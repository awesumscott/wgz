// expect: reject 6:10 shift left value must be less than the bit width of the lhs, which is 64
// tint: reject  Tint has no 64-bit integers
enable wgz_shader_int64;
@group(0) @binding(0) var<storage, read_write> o: array<i64, 2>;
@compute @workgroup_size(1) fn main() {
  o[0] = o[1] << 64u;
}
