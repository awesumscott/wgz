// expect: reject 2:31 const initializer requires a const-expression, but expression is a runtime-expression
fn f() { var v = 1; const c = v; }
