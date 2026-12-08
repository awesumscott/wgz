// expect: reject 4:10 no matching call to 'atomicAdd(atomic<u32>, u32)'
@group(0) @binding(0) var<storage, read_write> s: atomic<u32>;
@compute @workgroup_size(1) fn main() {
 let x = atomicAdd(s, 1u);
}
