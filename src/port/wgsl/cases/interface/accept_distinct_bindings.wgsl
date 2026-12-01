// expect: accept
@group(0) @binding(0) var<uniform> a: vec4f;
@group(0) @binding(1) var<uniform> b: vec4f;
@group(1) @binding(0) var<uniform> c: vec4f;
@group(1) @binding(0) var<uniform> d: vec4f;
@fragment fn fs() -> @location(0) vec4f { return a + b + c; }
@fragment fn fs2() -> @location(0) vec4f { return d; }
