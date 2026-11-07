// expect: accept
@group(0) @binding(0) var<storage, read_write> x: array<f32>;
fn g() { x[0] = 1.0; }
@vertex fn vs() -> @builtin(position) vec4f { return vec4f(); }
@fragment fn fs() { g(); }
@compute @workgroup_size(1) fn main() { g(); }
