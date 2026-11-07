// expect: reject 2:13 '@size' value must be a positive integer
struct S { @size(0) a: f32 }
