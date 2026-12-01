// expect: reject 2:11 '1e+42 / 0.0' cannot be represented as 'abstract-float'
const a = 1e42 / 0.0;
