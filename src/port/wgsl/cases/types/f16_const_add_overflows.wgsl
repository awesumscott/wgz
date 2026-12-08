// expect: reject 4:11 '65504.0 + 65504.0' cannot be represented as 'f16'
// tint: reject  the oracle device lacks shader-f16
enable f16;
const a = 65504h + 65504h;
