// expect: reject 3:39 array count (65536) must be less than 65536
// naga: accept  naga accepts large arrays outside storage buffers
@group(0) @binding(0) var<uniform> a: array<vec4f, 65536>;
@compute @workgroup_size(1) fn main() { }
