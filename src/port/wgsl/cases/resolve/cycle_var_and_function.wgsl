// expect: reject 2:1 cyclic dependency found: 'a' -> 'f' -> 'a'
var<private> a: i32 = f();
fn f() -> i32 { return a; }
