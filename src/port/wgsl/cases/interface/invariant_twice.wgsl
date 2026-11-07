// expect: reject 2:51 duplicate invariant attribute
@vertex fn vs() -> @builtin(position) @invariant @invariant vec4f { return vec4f(); }
