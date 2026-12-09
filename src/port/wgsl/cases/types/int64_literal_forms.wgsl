// expect: accept
// tint: reject  Tint has no 64-bit integers
enable wgz_shader_int64;
const a = array(0li, 1li, 0x7fffffffffffffffli, 9223372036854775807li, 0xfli);
const b = array(0lu, 1lu, 0xfffffffffffffffflu, 18446744073709551615lu, 0x1lu);
fn f() -> i64 { return a[2] + a[3]; }
fn g() -> u64 { return b[2] - b[3]; }
