// expect: reject 2:30 duplicate workgroup_size attribute
@compute @workgroup_size(1) @workgroup_size(2) fn main() {}
