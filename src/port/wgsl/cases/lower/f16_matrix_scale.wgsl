// expect: accept
// tint: reject  the oracle device lacks shader-f16
// run right(((1h, 2h), (3h, 4h)), 0.5h) = ((0.5h, 1h), (1.5h, 2h))
// run left(2h, ((1h, 2h), (3h, 4h))) = ((2h, 4h), (6h, 8h))
enable f16;
fn right(m: mat2x2h, s: f16) -> mat2x2h { return m * s; }
fn left(s: f16, m: mat2x2h) -> mat2x2h { return s * m; }
