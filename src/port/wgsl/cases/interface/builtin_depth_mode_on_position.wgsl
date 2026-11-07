// expect: reject 2:21 Builtin depth mode 'greater' cannot be used for '@builtin(position)'
@vertex fn vs() -> @builtin(position, greater) vec4f { return vec4f(); }
