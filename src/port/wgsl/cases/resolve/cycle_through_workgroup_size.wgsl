// expect: reject 3:1 cyclic dependency found: 'n' -> 'm' -> 'n'
@compute @workgroup_size(n) fn f() {}
const n = m;
const m = n;
