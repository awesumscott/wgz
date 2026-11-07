// expect: reject 2:49 built-in cannot be used by compute pipeline stage
@compute @workgroup_size(1) fn main() { let a = fwidth(1.0f); }
