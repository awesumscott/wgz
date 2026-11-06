// expect: reject 3:17 cannot use 'var v' as type
var<private> v: i32;
fn f() { var x: v; }
