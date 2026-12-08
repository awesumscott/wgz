// expect: accept
// tint: reject  the oracle device lacks shader-f16
enable f16;
const a = 0.1h + 0.2h;
const b = 2049h;
const c = 1h / 3h;
const d = -(65504h - 32h) / 1024h;
const e = 5.5h % 2h;
const g = 1h < 2h && 2h >= 2h && 1h != 0.5h;
fn f() -> vec4h { return vec4h(a, b, c, d) * e * f16(g); }
