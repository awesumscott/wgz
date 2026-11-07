// expect: reject 2:13 '@size' must be at least as big as the type's size (4)
struct S { @size(2) a: f32 }
