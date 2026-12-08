// expect: accept
// tint: reject  the oracle device lacks shader-f16
enable f16;
struct S { @align(2) a: f16, @size(6) b: vec2h, @align(8) c: f16 }
@group(0) @binding(0) var<storage, read_write> s: array<S, 4>;
@compute @workgroup_size(1) fn main() { s[1].c = s[0].a; }
