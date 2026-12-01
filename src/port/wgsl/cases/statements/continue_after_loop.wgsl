// expect: reject 2:30 continue statement must be in a loop
fn f() { for (;;) { break; } continue; }
