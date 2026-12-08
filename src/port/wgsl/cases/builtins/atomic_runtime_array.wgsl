// expect: accept
@group(0) @binding(0) var<storage, read_write> a: array<atomic<u32>>;
@compute @workgroup_size(1) fn main() {
 let n = arrayLength(&a); atomicAdd(&a[n - 1u], 1u);
}
