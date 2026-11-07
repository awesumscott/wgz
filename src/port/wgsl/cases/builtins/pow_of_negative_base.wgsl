// expect: reject 3:11 '-1.0 ^ 2.0' cannot be represented as 'abstract-float'
// naga: accept  naga does not reject this
const a = pow(-1.0, 2.0);
