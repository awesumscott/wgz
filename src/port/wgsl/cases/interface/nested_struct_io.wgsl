// expect: reject 3:12 nested structures cannot be used for entry point IO
struct A { @location(0) x: f32 }
struct S { a: A }
@fragment fn fs(s: S) {}
