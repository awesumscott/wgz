// expect: reject 2:13 '@align' value must be a positive, power-of-two integer
struct S { @align(-4) a: f32 }
