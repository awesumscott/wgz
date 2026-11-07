// expect: reject 2:20 redefinition of 'a'
struct S { a: f32, a: f32 }
