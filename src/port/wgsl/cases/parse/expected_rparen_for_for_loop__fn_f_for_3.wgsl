// expect: reject 2:18 expected ')' for for loop
fn f() { for (;; var x = 1) {} }