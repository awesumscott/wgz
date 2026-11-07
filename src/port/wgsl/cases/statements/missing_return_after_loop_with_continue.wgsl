// expect: reject 3:64 missing return at end of function
// tint: accept  the loop never exits, but naga does not see that
fn f() -> i32 { for (;;) { if (true) { continue; } return 1; } }
