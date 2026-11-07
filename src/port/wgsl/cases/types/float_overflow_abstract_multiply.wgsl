// expect: reject 2:11 '1.0000000000000001e+300 * 1.0000000000000001e+300' cannot be represented as 'abstract-float'
const a = 1e300 * 1e300;
