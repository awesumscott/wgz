// expect: reject 3:11 operator | is not supported on bool constants at module scope
// tint: accept
const a = vec2(true, false) | vec2(true, true);
