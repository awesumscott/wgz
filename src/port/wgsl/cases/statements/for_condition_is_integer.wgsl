// expect: reject 2:26 for-loop condition must be bool, got i32
fn f() { for (var i = 0; i; i++) { } }
