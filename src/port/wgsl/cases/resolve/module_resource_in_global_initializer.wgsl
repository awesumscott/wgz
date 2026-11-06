// expect: reject 3:11 'var u' cannot be referenced at module-scope
@group(0) @binding(0) var<uniform> u: vec4f;
const a = u;
