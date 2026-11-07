// expect: reject 2:12 '@align' is not valid for non-entry point function return types
fn f() -> @align(4) f32 { return 1.0; }
