// expect: reject 2:35 const initializer requires a const-expression, but expression is a runtime-expression
fn f(x: f32) { const a = sqrt(abs(x)); }
