// expect: reject 3:1 cyclic dependency found: 'f' -> 'g' -> 'f'
@must_use
fn f() -> i32 { return g(); }
@must_use
fn g() -> i32 { return f(); }
