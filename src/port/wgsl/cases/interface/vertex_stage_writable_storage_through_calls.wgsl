// expect: reject 4:10 var with 'storage' address space and 'read_write' access mode cannot be used by vertex pipeline stage
// naga: accept naga allows writable storage in the vertex stage
@group(0) @binding(0) var<storage, read_write> x: array<f32>;
fn g() { x[0] = 1.0; }
fn h() { g(); }
@vertex fn vs() -> @builtin(position) vec4f { h(); return vec4f(); }
