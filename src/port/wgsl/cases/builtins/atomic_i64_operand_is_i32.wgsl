// expect: reject 6:2 no matching call to 'atomicAdd(ptr<storage, atomic<i64>, read_write>, i32)'
// tint: reject  Tint has no 64-bit integers
enable wgz_shader_int64, wgz_shader_int64_atomics;
@group(0) @binding(0) var<storage, read_write> s: atomic<i64>;
@compute @workgroup_size(1) fn main() {
 atomicAdd(&s, 1i);
}
