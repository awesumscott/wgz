// expect: reject 4:11 e^12.0 cannot be represented as 'f16'
// tint: reject  the oracle device lacks shader-f16
enable f16;
const a = exp(12h);
