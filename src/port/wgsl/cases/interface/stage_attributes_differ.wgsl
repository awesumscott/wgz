// expect: reject 2:10 duplicate fragment attribute
@vertex @fragment fn fs() -> @builtin(position) vec4f { return vec4f(); }
