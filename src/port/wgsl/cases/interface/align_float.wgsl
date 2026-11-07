// expect: reject 2:13 '@align' value must be an 'i32' or 'u32'
struct S { @align(1.5) a: f32 }
