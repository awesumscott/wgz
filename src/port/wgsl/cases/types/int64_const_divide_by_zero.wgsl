// expect: reject 4:11 integer division by zero is invalid
// tint: reject  Tint has no 64-bit integers
enable wgz_shader_int64;
const a = 5li / 0li;
