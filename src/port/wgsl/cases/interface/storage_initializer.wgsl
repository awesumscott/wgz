// expect: reject 2:23 var of address space 'storage' cannot have an initializer. var initializers are only supported for the address spaces 'private' and 'function'
@group(0) @binding(0) var<storage> x: f32 = 1.0;
