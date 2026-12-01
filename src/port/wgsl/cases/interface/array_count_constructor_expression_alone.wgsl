// expect: accept
@compute @workgroup_size(1) fn main() { let x = array<f32, 65536>()[0]; }
