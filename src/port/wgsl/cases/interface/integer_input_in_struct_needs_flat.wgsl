// expect: reject 3:55 integral user-defined fragment inputs must have a '@interpolate(flat)' attribute
// naga: accept naga does not require flat on integer inputs
struct FI { @builtin(position) p: vec4f, @location(0) a: u32 }
@fragment fn fs(i: FI) {}
