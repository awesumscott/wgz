// expect: unsupported f16 in the immediate address space
// naga: reject  naga knows var<immediate> but not `requires immediate_address_space`
// tint: reject  the oracle device lacks shader-f16
enable f16;
requires immediate_address_space;
struct P { a: vec2f, b: f16 }
var<immediate> p: P;
@compute @workgroup_size(1) fn main() { let x = p.b; }
