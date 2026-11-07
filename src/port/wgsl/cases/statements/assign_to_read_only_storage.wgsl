// expect: reject 3:15 cannot store into a read-only type 'ref<storage, u32, read>'
@group(0) @binding(0) var<storage> s: array<u32>;
fn f() { s[0] = 1u; }
