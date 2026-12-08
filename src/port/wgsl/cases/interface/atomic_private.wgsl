// expect: reject 2:1 'atomic' variables must have 'storage' or 'workgroup' address space
var<private> w: atomic<u32>;

