// expect: reject 3:18 no matching call to 'arrayLength(ptr<uniform, array<vec4<f32>, 4>, read>)'
@group(0) @binding(0) var<uniform> h: array<vec4f, 4>;
fn f() { let n = arrayLength(&h); }
