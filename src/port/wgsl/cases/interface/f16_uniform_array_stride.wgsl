// expect: reject 4:23 uniform storage requires that array elements are aligned to 16 bytes, but array element of type 'vec3<f16>' has a stride of 8 bytes
// tint: reject  the oracle device lacks shader-f16
enable f16;
@group(0) @binding(0) var<uniform> u: array<vec3h, 2>;
@compute @workgroup_size(1) fn main() { let x = u[0]; }
