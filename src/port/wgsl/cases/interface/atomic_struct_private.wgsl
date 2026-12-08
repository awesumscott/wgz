// expect: reject 3:1 'atomic' variables must have 'storage' or 'workgroup' address space
struct T { a: atomic<u32> }
var<private> t: T;

