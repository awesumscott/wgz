// expect: reject 2:13 '@size' value must be a positive integer
struct S { @size(-4) a: f32 }
