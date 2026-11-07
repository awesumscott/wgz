// expect: reject 2:18 '@group' is not valid for function parameters
@fragment fn fs(@group(0) @builtin(position) a: vec4f) {}
