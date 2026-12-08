// expect: accept
@group(0) @binding(0) var<storage, read_write> s: atomic<u32>;
@compute @workgroup_size(1) fn main() {
 let j = atomicCompareExchangeWeak(&s, 1, 2u);
}
