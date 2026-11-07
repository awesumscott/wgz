// expect: reject 2:19 alignment must be a multiple of '16' bytes
struct S { @align(4) a: vec3f }
