// expect: reject 3:11 '@builtin(position)' appears multiple times as pipeline input
struct S { @builtin(position) p: vec4f }
@fragment fn fs(s: S, @builtin(position) q: vec4f) {}
