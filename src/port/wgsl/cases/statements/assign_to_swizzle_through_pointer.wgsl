// expect: reject 3:39 cannot assign to value of type 'vec2<f32>'
// tint: accept  Tint types a multi-component swizzle as assignable
fn f() { var v = vec3f(); let q = &v; (*q).xy = vec2f(); }
