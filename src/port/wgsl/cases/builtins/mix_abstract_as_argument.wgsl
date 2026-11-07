// expect: reject 3:31 built-in function 'mix' is not supported in a const-expression
// tint: accept  naga cannot evaluate this as a constant expression
fn f(x: f32) { let a = max(x, mix(1.0, 2.0, 0.5)); }
