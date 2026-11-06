// expect: reject 2:20 unable to parse right side of + expression
fn f() { for (; 1 +; ) {} }