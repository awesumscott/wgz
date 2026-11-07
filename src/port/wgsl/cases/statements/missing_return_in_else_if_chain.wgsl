// expect: reject 2:71 missing return at end of function
fn f() -> i32 { if (true) { return 1; } else if (false) { return 2; } }
