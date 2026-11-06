// expect: reject 3:30 integral user-defined fragment inputs must have a '@interpolate(flat)' attribute
// naga: accept  naga does not require flat on integer inputs
@fragment fn fs(@location(0) i: u32) -> @location(0) vec4f { return vec4f(f32(i)); }
