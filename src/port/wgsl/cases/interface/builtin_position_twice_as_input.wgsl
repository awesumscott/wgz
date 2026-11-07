// expect: reject 2:11 '@builtin(position)' appears multiple times as pipeline input
@fragment fn fs(@builtin(position) p: vec4f, @builtin(position) q: vec4f) {}
