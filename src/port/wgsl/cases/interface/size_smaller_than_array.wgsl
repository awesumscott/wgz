// expect: reject 2:13 '@size' must be at least as big as the type's size (8)
struct S { @size(4) a: array<f32, 2> }
