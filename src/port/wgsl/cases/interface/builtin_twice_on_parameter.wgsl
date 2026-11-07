// expect: reject 2:37 duplicate builtin attribute
@fragment fn fs(@builtin(position) @builtin(position) p: vec4f) {}
