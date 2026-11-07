// expect: reject 2:31 interpolation type must be 'flat' for integral user-defined IO types
@fragment fn fs(@location(0) @interpolate(perspective) a: u32) {}
