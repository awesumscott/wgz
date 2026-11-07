// expect: reject 2:19 value 4294967296 cannot be represented as 'i32'
struct S { @align(4294967296) a: f32 }
