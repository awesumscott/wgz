// expect: accept
fn f() -> array<f32, 65536> { return array<f32, 65536>(); }
@compute @workgroup_size(1) fn main() { }
