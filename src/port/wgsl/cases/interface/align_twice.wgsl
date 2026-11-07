// expect: reject 2:23 duplicate align attribute
struct S { @align(4) @align(8) a: f32 }
