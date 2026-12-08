// expect: reject 2:11 function return type must be a constructible type
fn f() -> atomic<u32> { var x: u32; }

