// expect: reject 3:18 no matching call to 'fwidth(abstract-int)'
// tint: accept  naga cannot evaluate this as a constant expression
fn f() { let a = fwidth(1); }
