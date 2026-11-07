// expect: accept
const G = 2u;
const B = 3;
@group(G) @binding(B) var<uniform> a: vec4f;
@group(0u) @binding(4294967295u) var<uniform> b: vec4f;
@group(1) @binding(0i) var<uniform> c: vec4f;
