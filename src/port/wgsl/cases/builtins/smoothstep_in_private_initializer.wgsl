// expect: reject 3:23 built-in function 'smoothstep' is not supported in a const-expression
// tint: accept  naga cannot evaluate this as a constant expression
var<private> a: f32 = smoothstep(0.0f, 1.0f, 0.5f);
