// expect: reject 3:17 array count (70001) must be less than 65536
// naga: accept  naga accepts large arrays outside storage buffers
var<private> a: array<f32, 70000 + 1>;
@compute @workgroup_size(1) fn main() { }
