// expect: reject 3:18 built-in function 'smoothstep' is not supported in a const-expression
// tint: accept  naga cannot evaluate this as a constant expression
fn f() { let a = smoothstep(0.0, 1.0, 0.5); }
