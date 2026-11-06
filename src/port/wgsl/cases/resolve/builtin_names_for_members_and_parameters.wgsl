// expect: accept
struct S { max: f32, sin: f32 }
fn f(vec4f: f32, read: f32) -> f32 { var s: S; s.max = vec4f; return s.sin + read; }
