// expect: accept
fn f() { var v = vec4f(); v.z = 1; v.y += 2.0; v[0] = v.w; }
