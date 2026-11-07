// expect: reject 2:36 '@location(0)' appears multiple times
struct S { @location(0) a: vec4f, @location(0) b: vec4f }
@fragment fn fs() -> S { return S(); }
