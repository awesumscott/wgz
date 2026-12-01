// expect: reject 2:18 '@location' value must be non-negative
@fragment fn fs(@location(-1) a: f32) {}
