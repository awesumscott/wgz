// expect: reject 4:1 var of address space 'immediate' cannot have an initializer. var initializers are only supported for the address spaces 'private' and 'function'
// naga: reject  naga knows var<immediate> but not `requires immediate_address_space`
requires immediate_address_space;
var<immediate> c: vec4f = vec4f(1.0);
@fragment fn fs() -> @location(0) vec4f { return c; }
