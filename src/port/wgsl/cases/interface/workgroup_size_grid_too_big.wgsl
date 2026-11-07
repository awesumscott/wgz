// expect: reject 2:40 total workgroup grid size cannot exceed 0xffffffff
@compute @workgroup_size(65535, 65535, 65535) fn main() {}
