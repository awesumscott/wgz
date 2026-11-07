// expect: reject 2:50 duplicate interpolate attribute
@fragment fn fs(@location(0) @interpolate(flat) @interpolate(flat) a: u32) {}
