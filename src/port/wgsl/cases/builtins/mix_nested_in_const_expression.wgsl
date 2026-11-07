// expect: reject 3:25 built-in function 'mix' is not supported in a const-expression
// tint: accept  naga cannot evaluate this as a constant expression
const a = 1.0f + 2.0f * mix(1.0f, 2.0f, 0.5f);
