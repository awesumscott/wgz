// expect: reject 2:17 return statement type must match its function return type, returned 'u32', expected 'i32'
fn f() -> i32 { return 1u; }
