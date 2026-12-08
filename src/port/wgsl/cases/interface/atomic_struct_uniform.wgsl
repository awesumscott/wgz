// expect: reject 3:23 'atomic' variables must have 'storage' or 'workgroup' address space
struct T { a: atomic<u32> }
@group(0) @binding(0) var<uniform> t: T;

