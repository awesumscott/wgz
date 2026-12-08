// expect: reject 4:6 cannot initialize 'let' of type 'u32' with value of type '__atomic_compare_exchange_result_u32'
@group(0) @binding(0) var<storage, read_write> s: atomic<u32>;
@compute @workgroup_size(1) fn main() {
 let j: u32 = atomicCompareExchangeWeak(&s, 1u, 2u);
}
