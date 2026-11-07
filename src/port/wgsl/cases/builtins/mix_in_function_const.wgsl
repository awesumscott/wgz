// expect: reject 3:20 built-in function 'mix' is not supported in a const-expression
// tint: accept  naga cannot evaluate this as a constant expression
fn f() { const a = mix(1.0f, 2.0f, 0.5f); }
