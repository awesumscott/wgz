// expect: reject 2:30 cannot dereference expression of type 'i32'
fn f() { var v = 1; let b = *v; }
