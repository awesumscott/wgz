// expect: reject 3:10 cannot assign to value of type 'i32'
fn g() -> i32 { return 1; }
fn f() { g() = 1; }
