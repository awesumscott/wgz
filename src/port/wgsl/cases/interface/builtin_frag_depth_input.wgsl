// expect: reject 3:18 '@builtin(frag_depth)' cannot be used for fragment shader input
@vertex fn vs() -> @builtin(position) vec4f { return vec4f(); }
@fragment fn fs(@builtin(frag_depth) p: f32) {}
