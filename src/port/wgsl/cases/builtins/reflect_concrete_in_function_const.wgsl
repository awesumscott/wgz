// expect: reject 3:20 built-in function 'reflect' is not supported in a const-expression
// tint: accept  naga cannot evaluate this as a constant expression
fn f() { const a = reflect(vec2f(1, 2), vec2f(0, 1)); }
