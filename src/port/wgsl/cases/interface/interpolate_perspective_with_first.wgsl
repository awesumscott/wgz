// expect: reject 2:31 'first' and 'either' sampling parameters can only be used with flat interpolation
@fragment fn fs(@location(0) @interpolate(perspective, first) a: f32) {}
