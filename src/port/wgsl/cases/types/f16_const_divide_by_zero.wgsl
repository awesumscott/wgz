// expect: reject 4:11 '1.0 / 0.0' cannot be represented as 'f16'
// tint: reject  the oracle device lacks shader-f16
enable f16;
const a = 1h / 0h;
