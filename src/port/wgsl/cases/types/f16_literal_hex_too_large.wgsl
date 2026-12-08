// expect: reject 4:11 value cannot be represented as 'f16'
// tint: reject  the oracle device lacks shader-f16
enable f16;
const a = 0x1p16h;
