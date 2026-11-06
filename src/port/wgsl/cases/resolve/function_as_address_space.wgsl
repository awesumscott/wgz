// expect: reject 3:5 cannot use function 'g' as address space
fn g() {}
var<g> x: i32;
