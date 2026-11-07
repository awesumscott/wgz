// expect: reject 3:43 builtin depth mode 'less' is not supported
// tint: accept Tint takes a depth mode on frag_depth, naga does not
@fragment fn fs() -> @builtin(frag_depth, less) f32 { return 0.0; }
