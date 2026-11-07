// expect: reject 2:1 struct size (0x17d784000) must not exceed 0xffffffff bytes
struct S { a: array<vec4f, 200000000>, b: array<vec4f, 200000000> }
