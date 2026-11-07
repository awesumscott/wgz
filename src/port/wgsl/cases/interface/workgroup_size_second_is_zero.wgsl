// expect: reject 2:29 '@workgroup_size' argument must be at least 1
@compute @workgroup_size(1, 0) fn main() {}
