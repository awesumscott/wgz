// expect: reject 2:28 expected builtin value name
@vertex fn f() -> @builtin(foo) vec4f { return vec4f(); }
