// expect: reject 2:26 '@workgroup_size' argument must be at least 1
@compute @workgroup_size(-1) fn main() {}
