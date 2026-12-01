// expect: reject 2:18 no matching call to 'mix(vec2<f32>, vec3<f32>, abstract-float)'
fn f() { let a = mix(vec2f(1), vec3f(1), 0.5); }
