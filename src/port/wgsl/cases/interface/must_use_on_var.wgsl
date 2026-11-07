// expect: reject 3:24 '@must_use' is not valid for module-scope 'var'
// naga: accept naga ignores the attribute on a variable
@group(0) @binding(0) @must_use var<uniform> u: vec4f;
