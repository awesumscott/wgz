// expect: reject 2:18 no matching call to 'mix(vec2<f32>, vec2<f32>, u32)'
fn f() { let a = mix(vec2f(1), vec2f(2), 1u); }
