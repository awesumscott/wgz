// expect: reject 2:23 cannot assign to 'const c'
fn f() { const c = 1; c = 2; }
