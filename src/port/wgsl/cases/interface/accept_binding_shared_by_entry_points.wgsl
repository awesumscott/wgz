// expect: accept
@group(0) @binding(0) var<uniform> u: vec4f;
@group(0) @binding(0) var<uniform> v: vec4f;
@vertex fn a() -> @builtin(position) vec4f { return u; }
@vertex fn b() -> @builtin(position) vec4f { return v; }
