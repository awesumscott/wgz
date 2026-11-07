// expect: reject 3:11 built-in function 'mix' is not supported in a const-expression
// tint: accept  naga cannot evaluate this as a constant expression
const a = mix(vec2(1.0, 2.0), vec2(3.0, 4.0), 0.5);
