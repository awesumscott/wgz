// expect: reject 2:18 '@builtin(vertex_index)' cannot be used for fragment shader input
@fragment fn fs(@builtin(vertex_index) p: u32) {}
