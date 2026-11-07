// expect: reject 3:11 inverseSqrt must be called with a value > 0
// naga: accept  naga does not reject this
const a = inverseSqrt(-4.0);
