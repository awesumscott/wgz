// expect: reject 3:20 const initializer requires a const-expression, but expression is a runtime-expression
fn g(a: f32) -> f32 { return a; }
fn f() { const c = g(1.0); }
