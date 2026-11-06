// expect: reject 3:28 'var n' cannot be referenced at module-scope
var<private> n: i32;
var<private> a: array<f32, n>;
