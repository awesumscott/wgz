// expect: reject 2:22 duplicate size attribute
struct S { @size(4) @size(8) a: f32 }
