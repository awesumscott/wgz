// expect: reject 3:18 cannot use 'const c' as call target
const c = 1;
fn f() { let x = c(); }
