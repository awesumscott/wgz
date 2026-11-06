// expect: reject 3:23 redeclaration of 'u'
@group(0) @binding(0) var<uniform> u: vec4f;
@group(0) @binding(1) var<uniform> u: vec4f;
