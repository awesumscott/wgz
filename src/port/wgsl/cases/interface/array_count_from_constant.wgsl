// expect: reject 4:17 array count (70000) must be less than 65536
// naga: accept  naga accepts large arrays outside storage buffers
const N = 70000;
var<private> a: array<f32, N>;
@compute @workgroup_size(1) fn main() { }
