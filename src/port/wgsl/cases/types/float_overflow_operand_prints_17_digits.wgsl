// expect: reject 2:11 '1.0000000000000001e+300 / 0.0' cannot be represented as 'abstract-float'
const a = 1e300 / 0.0;
