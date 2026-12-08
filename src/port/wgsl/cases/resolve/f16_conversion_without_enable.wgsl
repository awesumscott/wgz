// expect: reject 2:34 'f16' type used without 'f16' extension enabled
fn f(x: f32) -> f32 { return f32(f16(x)); }
