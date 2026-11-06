// expect: reject 2:18 cannot use function 'g' as value
fn f() { let x = g; }
fn g() {}
