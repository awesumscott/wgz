// expect: reject 2:43 '@builtin(frag_depth)' cannot be used for compute shader output
@compute @workgroup_size(1) fn main() -> @builtin(frag_depth) f32 { return 0; }
