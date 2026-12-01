// expect: reject 2:37 cannot modify 'let'
fn f() { var x = 1; x--; let y = 1; y--; }
