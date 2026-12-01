// expect: reject 3:23 array count (70000) must be less than 65536
// naga: accept  naga accepts large arrays outside storage buffers
struct S { x: u32, a: array<f32, 70000> }
var<private> v: S;
@compute @workgroup_size(1) fn main() { }
