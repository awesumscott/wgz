// expect: reject 3:14 cannot use type 'read' as access
struct read { a: f32 }
var<storage, read> x: array<f32>;
