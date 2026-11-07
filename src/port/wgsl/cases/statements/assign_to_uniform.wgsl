// expect: reject 3:14 cannot store into a read-only type 'ref<uniform, f32, read>'
@group(0) @binding(0) var<uniform> u: vec4f;
fn f() { u.x = 1.0; }
