// expect: reject 2:30 array byte size (0x100000000) must not exceed 0xffffffff bytes
var<private> a: array<vec4f, 268435456>;
