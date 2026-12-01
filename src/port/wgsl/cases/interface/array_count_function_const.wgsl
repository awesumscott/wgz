// expect: reject 3:47 array count (65536) must be less than 65536
// naga: accept  naga accepts large arrays outside storage buffers
@compute @workgroup_size(1) fn main() { const a = array<f32, 65536>(); }
