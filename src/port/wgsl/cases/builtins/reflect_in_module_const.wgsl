// expect: reject 3:11 built-in function 'reflect' is not supported in a const-expression
// tint: accept  naga cannot evaluate this as a constant expression
const a = reflect(vec2(1.0, 2.0), vec2(0.0, 1.0));
