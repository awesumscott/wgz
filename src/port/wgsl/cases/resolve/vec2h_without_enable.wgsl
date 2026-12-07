// expect: reject 2:17 'f16' type used without 'f16' extension enabled
fn f() { let x: vec2h = vec2h(); }
