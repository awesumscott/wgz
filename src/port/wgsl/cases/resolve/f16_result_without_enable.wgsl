// expect: reject 2:11 'f16' type used without 'f16' extension enabled
fn f() -> mat4x4h { return mat4x4h(); }
