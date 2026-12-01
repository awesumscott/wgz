// expect: reject 3:18 built-in function 'mix' is not supported in a const-expression
// tint: accept  naga cannot evaluate this as a constant expression
fn f() { let a = mix(1.0, 2.0, 0.5); }
