// expect: accept
@compute @workgroup_size(max(2, 3), min(1, 2)) fn main() {}
