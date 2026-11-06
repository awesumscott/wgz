// expect: reject 3:18 cannot use 'var v' as call target
var<private> v: i32;
fn f() { let x = v(); }
