// expect: accept
const N = 16384u;
const M = 4;
@compute @workgroup_size(N, M, 1u) fn main() {}
