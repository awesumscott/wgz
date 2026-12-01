// expect: reject 4:60 var with 'workgroup' address space cannot be used by vertex pipeline stage
// naga: accept naga does not restrict workgroup memory to compute
var<workgroup> w: array<f32, 4>;
@vertex fn vs() -> @builtin(position) vec4f { return vec4f(w[0]); }
