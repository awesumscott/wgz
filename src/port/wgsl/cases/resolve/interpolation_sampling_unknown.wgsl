// expect: reject 2:48 expected interpolation sampling name
@fragment fn f(@location(0) @interpolate(flat, foo) a: u32) {}
