// expect: reject 3:5 cannot use 'const uniform' as address space
const uniform = 1;
var<uniform> x: vec4f;
