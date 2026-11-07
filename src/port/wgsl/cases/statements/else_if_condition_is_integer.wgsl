// expect: reject 2:49 if statement condition must be bool, got abstract-int
fn f() { if (1 == 1) { } if (true) { } else if (3) { } }
