// expect: reject 2:37 missing return at end of function
fn f() -> i32 { for (;;) { break; } }
