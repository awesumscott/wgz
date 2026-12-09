// expect: accept
// naga: reject  naga evaluates no binary operator on 64-bit constants and no conversion of one to a 32-bit integer
// tint: reject  Tint has no 64-bit integers
enable wgz_shader_int64;
const a = 9223372036854775807li - 1li;
const b = 18446744073709551615lu / 3lu;
const c = (1lu << 63u) >> 62u;
const d = -(5li) * 3li;
const e = i64(5000000000lu) + 1li;
const f = u64(-1li);
const g = i32(4294967297li);
const h = array<i64, 3>(a, d, e);
var<private> x: array<i64, 3> = h;
fn k() -> u64 { return b + c + f; }
