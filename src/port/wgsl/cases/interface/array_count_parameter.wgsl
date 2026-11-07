// expect: reject 3:9 array count (65536) must be less than 65536
// naga: accept  naga accepts large arrays outside storage buffers
fn f(a: array<f32, 65536>) {}
@compute @workgroup_size(1) fn main() { }
