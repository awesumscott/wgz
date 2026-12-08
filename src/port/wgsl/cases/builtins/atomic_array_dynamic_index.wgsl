// expect: accept
@group(0) @binding(0) var<storage, read_write> a: array<atomic<u32>, 8>;
@compute @workgroup_size(8) fn main(@builtin(local_invocation_index) i: u32) { atomicAdd(&a[i], 1u); }

