// expect: reject 2:33 total workgroup grid size cannot exceed 0xffffffff
@compute @workgroup_size(65536, 65536, 1) fn main() {}
