// expect: reject 3:11 built-in function 'mix' is not supported in a const-expression
// tint: accept  naga cannot evaluate this as a constant expression
const a = mix(1, 2, 3);
