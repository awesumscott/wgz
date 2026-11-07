// expect: reject 3:29 integer division by zero is invalid
const n = 4u;
@compute @workgroup_size(n, 1 / 0)
fn f() {}
