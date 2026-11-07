// expect: reject 2:13 '@group' is not valid for 'struct' members
struct S { @group(0) a: f32 }
