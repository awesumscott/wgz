// expect: reject 4:20 cannot initialize 'let' of type 'f16' with value of type 'f32'
// tint: reject  the oracle device lacks shader-f16
enable f16;
fn f(x: f32) { let y: f16 = x; }
