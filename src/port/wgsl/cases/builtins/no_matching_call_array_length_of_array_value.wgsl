// expect: reject 3:18 no matching call to 'arrayLength(array<u32>)'
@group(0) @binding(0) var<storage> h: array<u32>;
fn f() { let n = arrayLength(h); }
