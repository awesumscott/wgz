// expect: reject 3:29 '@workgroup_size' argument must be at most 16384
// tint: accept Tint has no limit on a component below the grid total
@compute @workgroup_size(1, 16385) fn main() {}
