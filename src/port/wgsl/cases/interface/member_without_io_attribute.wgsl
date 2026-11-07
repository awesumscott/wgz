// expect: reject 2:12 missing entry point IO attribute
struct S { a: f32 }
@fragment fn fs(s: S) {}
