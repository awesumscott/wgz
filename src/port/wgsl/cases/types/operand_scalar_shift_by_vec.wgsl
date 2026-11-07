// expect: reject 2:18 no matching overload for 'operator << (i32, vec3<u32>)'
fn f() { let a = 1i << vec3u(); }
