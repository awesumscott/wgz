// expect: reject 2:17 '@builtin' is not valid for non-entry point function return types
fn helper() -> @builtin(position) vec4f { return vec4f(); }
