// expect: reject 2:17 return statement type must match its function return type, returned 'void', expected 'i32'
fn f() -> i32 { return; }
