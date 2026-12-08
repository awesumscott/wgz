// expect: reject 4:11 value 65520.0 cannot be represented as 'f16'
// tint: reject  the oracle device lacks shader-f16
enable f16;
const a = f16(65520.0);
