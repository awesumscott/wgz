// expect: reject 5:16 value 65536 cannot be represented as 'f16'
// naga: accept  naga converts an abstract-int to f16 without a range check
// tint: reject  the oracle device lacks shader-f16
enable f16;
const a: f16 = 65536;
