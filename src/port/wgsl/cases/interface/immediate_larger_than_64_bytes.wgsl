// expect: reject 5:1 the 'immediate' address space holds at most 64 bytes, but type 'S' is 80 bytes
// naga: reject  naga knows var<immediate> but not `requires immediate_address_space`
// tint: accept  Tint leaves the size to the API (maxImmediateSize); wgz's is fixed at 64 bytes
requires immediate_address_space;
var<immediate> c: S;
struct S { a: mat4x4f, b: vec4f }
@fragment fn fs() -> @location(0) vec4f { return c.b; }
