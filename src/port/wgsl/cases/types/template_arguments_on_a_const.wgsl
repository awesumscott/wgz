// expect: reject 3:18 variable 'k' does not take template arguments
const k = 1;
fn f() { let y = k<1>; }
