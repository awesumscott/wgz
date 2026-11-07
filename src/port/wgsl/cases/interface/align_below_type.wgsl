// expect: reject 2:19 alignment must be a multiple of '4' bytes
struct S { @align(1) a: f32 }
