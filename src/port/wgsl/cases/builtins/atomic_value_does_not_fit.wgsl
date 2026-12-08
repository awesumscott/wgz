// expect: reject 5:24 value -1 cannot be represented as 'u32'
@group(0) @binding(0) var<storage, read_write> s: atomic<u32>;
@compute @workgroup_size(1) fn main() {
 let x = atomicAdd(&s, 1);
 let y = atomicAdd(&s, -1);
}
