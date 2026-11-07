// expect: reject 2:38 '@builtin(position)' cannot be used for compute shader input
@compute @workgroup_size(1) fn main(@builtin(position) id: vec4f) {}
