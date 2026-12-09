// expect: reject 4:16 'i64' type used without 'wgz_shader_int64' extension enabled
// naga: accept  naga has i64 without a directive
// tint: reject  Tint has no 64-bit integers
fn f() -> vec2<i64> { return vec2<i64>(); }
