// expect: reject 2:22 break statement must be in a loop or switch case
fn f() { if (true) { break; } }
