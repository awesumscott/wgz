// expect: reject 3:18 '@invariant' must be applied to a '@builtin(position)'
struct S { @location(0) a: f32 }
@fragment fn fs(@invariant s: S) {}
