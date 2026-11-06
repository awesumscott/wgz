// expect: reject 2:23 user-declared functions cannot be called at module-scope
var<private> a: i32 = f();
fn f() -> i32 { return 1; }
