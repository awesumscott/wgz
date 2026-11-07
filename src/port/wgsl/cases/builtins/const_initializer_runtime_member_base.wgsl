// expect: reject 2:28 const initializer requires a const-expression, but expression is a runtime-expression
fn f(x: vec2f) { const a = x.y; }
