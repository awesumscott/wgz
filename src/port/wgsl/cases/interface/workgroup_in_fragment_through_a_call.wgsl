// expect: reject 4:29 var with 'workgroup' address space cannot be used by fragment pipeline stage
// naga: accept naga does not restrict workgroup memory to compute
var<workgroup> w: array<f32, 4>;
fn helper() -> f32 { return w[0]; }
@fragment fn fs() -> @location(0) vec4f { return vec4f(helper()); }
