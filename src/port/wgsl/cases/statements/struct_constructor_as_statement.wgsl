// expect: reject 3:10 value constructor evaluated but not used
struct S { a: i32 }
fn f() { S(1); }
