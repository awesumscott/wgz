// expect: reject 2:49 discard statement cannot be used in vertex pipeline stage
@vertex fn main() -> @builtin(position) vec4f { discard; return vec4f(); }
