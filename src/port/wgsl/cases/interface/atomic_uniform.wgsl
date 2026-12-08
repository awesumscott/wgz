// expect: reject 2:23 'atomic' variables must have 'storage' or 'workgroup' address space
@group(0) @binding(0) var<uniform> u: atomic<u32>;

