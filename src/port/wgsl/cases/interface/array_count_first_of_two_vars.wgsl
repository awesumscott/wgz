// expect: reject 3:48 array count (65536) must be less than 65536
// naga: accept  naga accepts large arrays outside storage buffers
@compute @workgroup_size(1) fn main() { var a: array<f32, 65536>; var b: array<f32, 70000>; }
