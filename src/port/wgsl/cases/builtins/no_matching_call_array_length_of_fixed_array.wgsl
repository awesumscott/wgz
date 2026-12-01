// expect: reject 3:18 no matching call to 'arrayLength(ptr<storage, array<u32, 4>, read>)'
@group(0) @binding(0) var<storage> h: array<u32, 4>;
fn f() { let n = arrayLength(&h); }
