// expect: reject 3:24 built-in function 'mix' is not supported in a const-expression
// tint: accept  naga cannot evaluate this as a constant expression
fn f(x: f32) { let a = mix(1.0, 2.0, 0.5) * x; }
