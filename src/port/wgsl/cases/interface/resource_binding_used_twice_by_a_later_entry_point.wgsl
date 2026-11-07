// expect: reject 4:23 entry point 'vs2' references multiple variables that use the same resource binding '@group(0)', '@binding(0)'
@group(0) @binding(0) var<uniform> u: vec4f;
@vertex fn vs() -> @builtin(position) vec4f { return vec4f(); }
@group(0) @binding(0) var<uniform> v: vec4f;
@vertex fn vs2() -> @builtin(position) vec4f { return u + v; }
