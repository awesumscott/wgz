// expect: reject 3:1 use of variable address space 'immediate' requires the immediate_address_space language feature, which is not allowed in the current environment
// tint: accept  Chrome's Tint allows the language feature without `requires`
var<immediate> c: vec4f;
@fragment fn fs() -> @location(0) vec4f { return c; }
