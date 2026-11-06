// expect: reject 3:23 'var a' cannot be referenced at module-scope
var<private> a: i32;
var<private> b: i32 = a;
