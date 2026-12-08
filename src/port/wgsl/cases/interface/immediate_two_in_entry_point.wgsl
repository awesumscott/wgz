// expect: reject 7:11 entry point 'fs' uses two different 'immediate' variables.
// naga: reject  naga knows var<immediate> but not `requires immediate_address_space`
requires immediate_address_space;
var<immediate> a: vec4f;
var<immediate> b: vec4f;
fn g() -> vec4f { return b; }
@fragment fn fs() -> @location(0) vec4f { return a + g(); }
