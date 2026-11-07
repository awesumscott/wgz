// expect: reject 3:11 built-in function 'smoothstep' is not supported in a const-expression
// tint: accept  naga cannot evaluate this as a constant expression
const a = smoothstep(0.0f, 1.0f, 0.5f);
