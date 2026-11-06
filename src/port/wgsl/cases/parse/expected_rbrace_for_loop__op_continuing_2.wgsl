// expect: reject 2:32 expected '}' for loop
fn f() { loop { continuing { } break; } }