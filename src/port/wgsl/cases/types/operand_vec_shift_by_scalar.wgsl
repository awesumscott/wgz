// expect: reject 2:18 no matching overload for 'operator >> (vec3<i32>, u32)'
fn f() { let a = vec3i() >> 1u; }
