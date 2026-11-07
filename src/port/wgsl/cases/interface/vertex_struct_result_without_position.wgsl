// expect: reject 3:9 a vertex shader must include the 'position' builtin in its return type
struct VO { @location(0) a: vec4f }
@vertex fn vs() -> VO { return VO(); }
