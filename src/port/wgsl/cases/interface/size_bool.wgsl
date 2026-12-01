// expect: reject 2:13 '@size' value must be an 'i32' or 'u32'
struct S { @size(true) a: f32 }
