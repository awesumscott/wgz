// expect: reject 2:11 '10000000000000000000000.0 / 0.0' cannot be represented as 'abstract-float'
const a = 1e22 / 0.0;
