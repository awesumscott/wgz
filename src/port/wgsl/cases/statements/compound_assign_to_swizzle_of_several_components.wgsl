// expect: reject 3:27 cannot assign to value of type 'vec2<f32>'
// tint: accept  Tint types a multi-component swizzle as assignable
fn f() { var v = vec3f(); v.xy += vec2f(1.0); }
