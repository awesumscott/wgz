// expect: reject 4:11 value cannot be represented as 'u64'
// tint: reject  Tint has no 64-bit integers
enable wgz_shader_int64;
const a = 18446744073709551616lu;
