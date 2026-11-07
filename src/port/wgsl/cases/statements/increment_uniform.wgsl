// expect: reject 3:13 cannot modify read-only type 'ref<uniform, u32, read>'
@group(0) @binding(0) var<uniform> u: vec4u;
fn f() { u.x++; }
