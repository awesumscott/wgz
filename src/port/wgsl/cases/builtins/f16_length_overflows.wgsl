// expect: reject 5:11 '300.0 * 300.0' cannot be represented as 'f16'
// naga: accept  naga does not check an f16 dot product for overflow
// tint: reject  the oracle device lacks shader-f16
enable f16;
const a = length(vec2h(300, 4));
