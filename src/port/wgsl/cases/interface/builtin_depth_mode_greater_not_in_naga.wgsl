// expect: reject 3:43 builtin depth mode 'greater' is not supported
// tint: accept Tint takes a depth mode on frag_depth, naga does not
@fragment fn fs() -> @builtin(frag_depth, greater) f32 { return 0.0; }
