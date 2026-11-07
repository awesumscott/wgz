// expect: reject 2:1 var of address space 'workgroup' cannot have an initializer. var initializers are only supported for the address spaces 'private' and 'function'
var<workgroup> w: f32 = 1.0;
