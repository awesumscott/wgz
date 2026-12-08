// expect: reject 2:23 'f16' type used without 'f16' extension enabled
fn f() { let v = vec2<f16>(1.0, 2.0); }
