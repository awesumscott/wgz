// expect: reject 4:11 'i64' type used without 'wgz_shader_int64' extension enabled
// naga: accept  naga has 64-bit literals without a directive
// tint: reject  Tint has no 64-bit integers
const a = 5li;
