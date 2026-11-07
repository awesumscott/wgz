// expect: reject 3:24 '@location(0)' appears multiple times
struct S { @location(0) a: f32 }
@fragment fn fs(s: S, @location(0) b: f32) {}
