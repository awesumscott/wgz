// expect: reject 2:31 flat interpolation can only use 'first' and 'either' sampling parameters
@fragment fn fs(@location(0) @interpolate(flat, sample) a: vec2<i32>) {}
