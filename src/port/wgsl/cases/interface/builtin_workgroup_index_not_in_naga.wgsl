// expect: reject 3:38 '@builtin(workgroup_index)' is not supported by naga
// tint: accept Tint has workgroup_index, naga does not
@compute @workgroup_size(1) fn main(@builtin(workgroup_index) i: u32) {}
