// expect: accept
// tint: reject  the oracle device lacks shader-f16
enable f16;
var<workgroup> w: array<vec3h, 4>;
var<private> p: f16 = 1.5h;
var<private> q: mat2x2h;
@compute @workgroup_size(4) fn main(@builtin(local_invocation_index) i: u32) { w[i] = vec3h(p) + q[0].xyx; workgroupBarrier(); p = w[(i + 1) % 4].z; }
