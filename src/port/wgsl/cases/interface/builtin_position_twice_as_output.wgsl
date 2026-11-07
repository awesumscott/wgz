// expect: reject 3:9 '@builtin(position)' appears multiple times as pipeline output
struct VO { @builtin(position) p: vec4f, @builtin(position) q: vec4f }
@vertex fn vs() -> VO { return VO(); }
