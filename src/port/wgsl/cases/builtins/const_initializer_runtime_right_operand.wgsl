// expect: reject 2:34 const initializer requires a const-expression, but expression is a runtime-expression
fn f(x: f32) { const a = 1 + 2 * x; }
