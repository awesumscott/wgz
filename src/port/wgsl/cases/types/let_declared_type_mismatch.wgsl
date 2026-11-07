// expect: reject 2:30 cannot initialize 'let' of type 'i32' with value of type 'f32'
fn f() { let a: f32 = 1; let d: i32 = a; }
