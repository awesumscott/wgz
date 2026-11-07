// expect: reject 2:13 '@must_use' is not valid for 'struct' members
struct S { @must_use a: f32 }
