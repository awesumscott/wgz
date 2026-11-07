// expect: reject 3:11 '@workgroup_size' arguments must be of the same type, either 'i32' or 'u32'
// naga: accept naga takes the sizes as they come
@compute @workgroup_size(1u, 2i) fn main() {}
