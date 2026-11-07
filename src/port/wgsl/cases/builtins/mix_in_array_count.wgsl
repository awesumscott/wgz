// expect: reject 3:32 built-in function 'mix' is not supported in a const-expression
// tint: accept  naga cannot evaluate this as a constant expression
var<private> a: array<f32, u32(mix(2.0f, 4.0f, 0.5f))>;
