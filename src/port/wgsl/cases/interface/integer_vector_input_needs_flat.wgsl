// expect: reject 3:30 integral user-defined fragment inputs must have a '@interpolate(flat)' attribute
// naga: accept naga does not require flat on integer inputs
@fragment fn fs(@location(2) a: vec3<i32>) {}
