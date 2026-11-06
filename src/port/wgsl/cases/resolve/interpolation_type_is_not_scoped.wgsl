// expect: reject 3:42 expected interpolation type name
const flat = 1;
@fragment fn f(@location(0) @interpolate(bar) a: u32) {}
