// expect: reject 3:20 built-in function 'smoothstep' is not supported in a const-expression
// tint: accept  naga cannot evaluate this as a constant expression
fn f() { const a = smoothstep(vec2f(0), vec2f(1), vec2f(0.5)); }
