// expect: reject 2:19 alignment must be a multiple of '16' bytes
struct S { @align(8) a: vec4f }
