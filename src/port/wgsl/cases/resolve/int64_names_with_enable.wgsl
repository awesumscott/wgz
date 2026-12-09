// expect: accept
// tint: reject  Tint has no 64-bit integers
enable wgz_shader_int64;
var<private> a: i64;
var<private> b: u64;
var<private> c: vec2<i64>;
var<private> d: vec4<u64>;
var<private> e: array<vec3<u64>, 2>;
struct S { x: i64, y: u64, z: vec2<i64> }
var<private> g: S;
var<workgroup> w: array<u64, 4>;
