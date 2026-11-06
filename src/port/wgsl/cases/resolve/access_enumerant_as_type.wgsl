// expect: reject 2:23 cannot use access enumerant 'read' as type
fn f() { var x: array<read, 4>; }
