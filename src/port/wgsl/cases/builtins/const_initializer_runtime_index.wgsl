// expect: reject 2:38 const initializer requires a const-expression, but expression is a runtime-expression
fn f(x: u32) { const a = array(1, 2)[x]; }
