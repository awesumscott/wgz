// expect: reject 3:15 array count (70000) must be less than 65536
// naga: accept  naga accepts large arrays outside storage buffers
struct A { a: array<vec4f, 70000> }
@group(0) @binding(0) var<uniform> v: A;
@compute @workgroup_size(1) fn main() { }
