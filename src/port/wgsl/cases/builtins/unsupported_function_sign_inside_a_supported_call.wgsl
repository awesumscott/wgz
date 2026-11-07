// expect: unsupported sign
fn f(x: vec2f) -> vec2f { return max(sign(x), vec2f(0)); }
