// expect: reject 2:40 '@workgroup_size' is not valid for entry point return types
@vertex fn vs() -> @builtin(position) @workgroup_size(1) vec4f { return vec4f(); }
