// expect: reject 4:30 no matching overload for 'operator - (u64)'
// tint: reject  Tint has no 64-bit integers
enable wgz_shader_int64;
fn f(x: u64) -> u64 { return -x; }
