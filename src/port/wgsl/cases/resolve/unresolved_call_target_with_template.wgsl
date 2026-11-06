// expect: reject 2:18 unresolved call target 'foo'
fn f() { let x = foo<i32>(); }
