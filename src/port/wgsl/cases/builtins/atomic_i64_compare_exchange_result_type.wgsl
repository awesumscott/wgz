// expect: reject 6:6 cannot initialize 'let' of type 'i64' with value of type '__atomic_compare_exchange_result_i64'
// tint: reject  Tint has no 64-bit integers
enable wgz_shader_int64, wgz_shader_int64_atomics;
@group(0) @binding(0) var<storage, read_write> s: atomic<i64>;
@compute @workgroup_size(1) fn main() {
 let j: i64 = atomicCompareExchangeWeak(&s, 1li, 2li);
}
