// expect: accept
struct S { a: f32, b: i32 }
struct T { s: S, v: vec2f, arr: array<u32, 2> }
const a = S(1, 2);
const b = S();
const c = S(1, 2).b;
const d = T(S(), vec2f(), array<u32, 2>(1, 2));
const e = T().s.a;
