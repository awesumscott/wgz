// expect: reject 4:11 value cannot be represented as 'i64'
// tint: reject  Tint has no 64-bit integers
enable wgz_shader_int64;
const a = 9223372036854775808li;
