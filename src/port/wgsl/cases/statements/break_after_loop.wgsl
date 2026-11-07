// expect: reject 2:42 break statement must be in a loop or switch case
fn f() { for (var i = 0; i < 2; i++) { } break; }
