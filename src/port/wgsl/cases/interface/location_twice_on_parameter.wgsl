// expect: reject 2:31 duplicate location attribute
@fragment fn fs(@location(0) @location(1) a: f32) {}
