// expect: reject 2:18 no matching call to 'cross(vec3<i32>, vec3<i32>)'
fn f() { let a = cross(vec3i(1), vec3i(2)); }
