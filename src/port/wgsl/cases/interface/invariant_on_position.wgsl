// expect: accept
struct VO { @builtin(position) @invariant p: vec4f, @location(0) a: f32 }
@vertex fn vs() -> VO { return VO(); }
@vertex fn vs2() -> @invariant @builtin(position) vec4f { return vec4f(); }
