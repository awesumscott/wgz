// expect: reject 2:28 cannot use 'let l' as type
fn f() { let l = 1; var x: l; }
