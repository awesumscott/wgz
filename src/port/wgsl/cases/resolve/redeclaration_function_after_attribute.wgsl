// expect: reject 3:11 redeclaration of 'f'
fn f() {}
@must_use fn f() -> i32 { return 1; }
