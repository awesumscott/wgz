// expect: reject 2:18 '@location' must be an 'i32' or 'u32' value
@fragment fn fs(@location(1.5) a: f32) {}
