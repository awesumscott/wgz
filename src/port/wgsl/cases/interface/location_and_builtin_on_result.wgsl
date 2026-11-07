// expect: reject 2:40 multiple entry point IO attributes
@vertex fn vs() -> @builtin(position) @location(0) vec4f { return vec4f(); }
