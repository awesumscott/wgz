// expect: reject 3:14 cannot use function 'read' as access
fn read() {}
var<storage, read> x: array<f32>;
