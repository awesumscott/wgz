// expect: reject 3:31 'first' and 'either' sampling parameters can only be used with flat interpolation
@vertex fn vs() -> @builtin(position) vec4f { return vec4f(); }
@fragment fn fs(@location(0) @interpolate(linear, either) a: f32) {}
