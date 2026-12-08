// expect: reject 5:11 value 100000 cannot be represented as 'f16'
// naga: accept  naga converts to f16 without a range check
// tint: reject  the oracle device lacks shader-f16
enable f16;
const a = f16(100000i);
