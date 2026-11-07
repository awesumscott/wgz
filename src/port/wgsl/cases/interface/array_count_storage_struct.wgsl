// expect: accept
struct S { a: array<f32, 70000> }
@group(0) @binding(0) var<storage, read_write> v: S;
@compute @workgroup_size(1) fn main() { }
