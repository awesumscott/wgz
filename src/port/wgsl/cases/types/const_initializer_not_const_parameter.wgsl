// expect: reject 2:26 const initializer requires a const-expression, but expression is a runtime-expression
fn f(p: i32) { const c = p; }
