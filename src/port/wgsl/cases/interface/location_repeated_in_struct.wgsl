// expect: reject 2:34 '@location(0)' appears multiple times
struct S { @location(0) a: f32, @location(0) b: f32 }
@fragment fn fs(s: S) {}
