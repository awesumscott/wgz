// expect: reject 4:23 entry point 'fs' references multiple variables that use the same resource binding '@group(0)', '@binding(0)'
@group(0) @binding(0) var<uniform> u: vec4f;
@group(1) @binding(0) var<uniform> v: vec4f;
@group(0) @binding(0) var<uniform> w: vec4f;
fn g() -> vec4f { return w + v; }
@fragment fn fs() -> @location(0) vec4f { return u + g(); }
