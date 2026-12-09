// expect: reject 4:38 no matching overload for 'operator + (i64, i32)'
// tint: reject  Tint has no 64-bit integers
enable wgz_shader_int64;
fn f(x: i64, y: i32) -> i64 { return x + y; }
