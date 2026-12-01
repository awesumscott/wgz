// expect: reject 3:55 integral user-defined vertex outputs must have a '@interpolate(flat)' attribute
// naga: accept naga does not require flat on integer outputs
struct VO { @builtin(position) p: vec4f, @location(0) a: u32 }
@vertex fn vs() -> VO { return VO(); }
