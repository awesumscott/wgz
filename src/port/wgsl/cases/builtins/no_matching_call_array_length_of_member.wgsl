// expect: reject 4:18 no matching call to 'arrayLength(ptr<storage, u32, read>)'
struct S { a: u32, b: array<u32> }
@group(0) @binding(0) var<storage> g: S;
fn f() { let n = arrayLength(&g.a); }
