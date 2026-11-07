// expect: reject 3:12 '@location' is not valid for non-entry point function parameters
@vertex fn vs() -> @builtin(position) vec4f { return vec4f(); }
fn helper(@location(0) a: f32) {}
