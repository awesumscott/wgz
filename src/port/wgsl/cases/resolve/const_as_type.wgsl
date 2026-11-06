// expect: reject 3:17 cannot use 'const c' as type
const c = 1;
var<private> x: c;
