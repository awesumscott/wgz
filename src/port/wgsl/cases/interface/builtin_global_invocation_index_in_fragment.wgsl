// expect: reject 2:18 '@builtin(global_invocation_index)' cannot be used for fragment shader input
@fragment fn fs(@builtin(global_invocation_index) i: u32) {}
