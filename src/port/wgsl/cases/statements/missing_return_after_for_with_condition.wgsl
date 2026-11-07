// expect: reject 2:59 missing return at end of function
fn f() -> i32 { for (var i = 0; i < 2; i++) { return 1; } }
