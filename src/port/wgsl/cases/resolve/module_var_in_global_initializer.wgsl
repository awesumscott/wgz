// expect: reject 3:11 'var a' cannot be referenced at module-scope
var<private> a: i32;
const b = a;
