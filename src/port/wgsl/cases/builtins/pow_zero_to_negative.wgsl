// expect: reject 3:11 '0.0 ^ -1.0' cannot be represented as 'abstract-float'
// naga: accept  naga does not reject this
const a = pow(0.0, -1.0);
