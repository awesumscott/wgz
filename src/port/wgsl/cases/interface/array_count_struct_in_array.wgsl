// expect: reject 3:15 array count (70000) must be less than 65536
// naga: accept  naga accepts large arrays outside storage buffers
struct A { a: array<f32, 70000> }
var<private> v: array<A, 2>;
@compute @workgroup_size(1) fn main() { }
