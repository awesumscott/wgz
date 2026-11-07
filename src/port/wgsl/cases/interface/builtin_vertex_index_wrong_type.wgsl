// expect: reject 2:16 store type of '@builtin(vertex_index)' must be 'u32'
@vertex fn vs(@builtin(vertex_index) a: i32) -> @builtin(position) vec4f { return vec4f(); }
