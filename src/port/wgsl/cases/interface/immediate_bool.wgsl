// expect: reject 4:19 type 'bool' cannot be used in address space 'immediate' as it is non-host-shareable
// naga: reject  naga knows var<immediate> but not `requires immediate_address_space`
requires immediate_address_space;
var<immediate> c: bool;
@fragment fn fs() -> @location(0) vec4f { return vec4f(f32(c)); }
