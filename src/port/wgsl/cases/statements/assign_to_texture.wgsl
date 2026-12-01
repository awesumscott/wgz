// expect: reject 3:12 storage type of assignment must be constructible
@group(0) @binding(0) var t: texture_2d<f32>;
fn f() { t = t; }
