// expect: reject 2:40 '@blend_src' is not valid for entry point return types
@vertex fn vs() -> @builtin(position) @blend_src(0) vec4f { return vec4f(); }
