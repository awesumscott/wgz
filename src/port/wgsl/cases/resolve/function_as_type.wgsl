// expect: reject 3:17 cannot use function 'g' as type
fn g() {}
fn f() { var x: g; }
