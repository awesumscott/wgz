// expect: reject 2:33 missing entry point IO attribute
struct S { @location(0) a: f32, b: f32 }
@fragment fn fs(s: S) {}
