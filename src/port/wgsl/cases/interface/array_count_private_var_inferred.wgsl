// expect: reject 3:1 array count (65536) must be less than 65536
// naga: accept  naga accepts large arrays outside storage buffers
var<private> a = array<f32, 65536>();
@compute @workgroup_size(1) fn main() { }
