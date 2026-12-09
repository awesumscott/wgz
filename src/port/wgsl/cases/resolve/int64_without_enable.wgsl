// expect: reject 4:17 'i64' type used without 'wgz_shader_int64' extension enabled
// naga: accept  naga has i64 without a directive
// tint: reject  Tint has no 64-bit integers
var<private> a: i64;
