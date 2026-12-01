// expect: reject 3:24 no matching call to 'arrayLength(ptr<uniform, u32, read>)'
@group(0) @binding(0) var<uniform> x: u32;
fn f() -> u32 { return arrayLength(&x); }
