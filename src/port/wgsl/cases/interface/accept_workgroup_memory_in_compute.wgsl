// expect: accept
var<workgroup> w: array<f32, 4>;
var<workgroup> v: vec4<bool>;
fn g(i: u32) -> f32 { return w[i]; }
@compute @workgroup_size(4) fn main(@builtin(local_invocation_index) i: u32) { w[i] = 1.0; v.x = g(i) > 0.5; }
