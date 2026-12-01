// expect: reject 2:11 '100000000000000000620008645040778319495168.0 / 0.0' cannot be represented as 'abstract-float'
const a = 1e41 / 0.0;
