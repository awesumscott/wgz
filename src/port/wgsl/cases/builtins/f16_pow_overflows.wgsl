// expect: reject 5:11 '10.0 ^ 5.0' cannot be represented as 'f16'
// naga: accept  naga does not check an f16 pow for overflow
// tint: reject  the oracle device lacks shader-f16
enable f16;
const a = pow(10h, 5h);
