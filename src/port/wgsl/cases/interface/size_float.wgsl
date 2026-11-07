// expect: reject 2:23 '@size' value must be an 'i32' or 'u32'
struct S { @align(4) @size(1.5) a: f32 }
