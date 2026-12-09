// expect: reject 4:18 'u64' type used without 'wgz_shader_int64' extension enabled
// naga: accept  naga has u64 without a directive
// tint: reject  Tint has no 64-bit integers
fn f() { var a = u64(1); }
