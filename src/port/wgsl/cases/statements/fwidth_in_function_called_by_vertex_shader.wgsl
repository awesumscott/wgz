// expect: reject 2:30 built-in cannot be used by vertex pipeline stage
fn g(x: f32) -> f32 { return fwidth(x); }
@vertex fn main() -> @builtin(position) vec4f { return vec4f(g(1.0f)); }
