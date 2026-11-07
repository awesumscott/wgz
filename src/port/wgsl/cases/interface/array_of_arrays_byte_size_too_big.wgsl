// expect: reject 2:40 array byte size (0x1fffffffc) must not exceed 0xffffffff bytes
var<private> a: array<array<array<f32, 2147483647>, 2147483647>, 2147483647>;
