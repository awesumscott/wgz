// expect: reject 4:11 sqrt must be called with a value >= 0
// tint: reject  the oracle device lacks shader-f16
enable f16;
const a = sqrt(-1h);
