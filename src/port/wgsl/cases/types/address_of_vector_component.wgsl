// expect: reject 2:36 cannot take the address of a vector component
fn f() { var v = vec3f(); let b = &v.x; }
