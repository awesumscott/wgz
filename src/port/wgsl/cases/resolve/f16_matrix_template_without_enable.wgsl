// expect: reject 2:25 'f16' type used without 'f16' extension enabled
fn f() { let m = mat2x3<f16>(); }
