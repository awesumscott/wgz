// expect: reject 2:10 function-scope 'var' declaration must use 'function' address space
fn f() { var<private> a: f32; }
