// expect: reject 2:1 struct size (0x135f1b400) must not exceed 0xffffffff bytes
struct S { a: array<vec4f, 200000000>, @size(2000000000) b: f32 }
