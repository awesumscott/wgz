// expect: reject 2:29 unresolved value 'n'
@vertex fn f() -> @location(n) vec4f { return vec4f(); }
