// expect: unsupported hexadecimal f16 literal
// naga: reject  naga refuses a hexadecimal float literal with the h suffix as not representable
// tint: reject  the oracle device lacks shader-f16
enable f16;
const a = 0x1p-2h;
