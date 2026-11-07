// expect: unsupported phony assignment
fn g() -> i32 { return 1; }
fn f() { _ = g(); }
