// expect: accept
const n = 4u;
@compute @workgroup_size(n, 1, n * 2)
fn f() {}
