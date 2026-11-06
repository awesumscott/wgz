// expect: reject 2:25 expected builtin value name
@fragment fn f(@builtin(foo) a: vec4f) {}
