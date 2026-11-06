// expect: reject 2:42 expected interpolation type name
@fragment fn f(@location(0) @interpolate(foo) a: f32) {}
