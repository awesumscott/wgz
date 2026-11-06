// expect: reject 2:11 user-declared functions cannot be called at module-scope
const a = f();
fn f() -> i32 { return 1; }
