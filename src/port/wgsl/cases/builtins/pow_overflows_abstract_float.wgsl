// expect: reject 3:11 '2.0 ^ 2000.0' cannot be represented as 'abstract-float'
// naga: accept  naga does not reject this
const a = pow(2.0, 2000.0);
