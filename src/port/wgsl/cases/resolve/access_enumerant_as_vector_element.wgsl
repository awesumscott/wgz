// expect: reject 2:23 cannot use access enumerant 'read' as type
fn f() { let x = vec3<read>(); }
