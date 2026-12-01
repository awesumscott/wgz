// expect: reject 2:23 '@builtin(position)' cannot be used for fragment shader output
@fragment fn fs() -> @builtin(position) vec4f { return vec4f(); }
