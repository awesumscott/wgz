// expect: reject 2:11 '1e+308 + 1e+308' cannot be represented as 'abstract-float'
const a = 1e308 + 1e308;
