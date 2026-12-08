// expect: reject 5:11 value cannot be represented as 'f16'
// naga: accept  naga rounds a literal just above the largest f16 down to it
// tint: reject  the oracle device lacks shader-f16
enable f16;
const a = 65505.0h;
