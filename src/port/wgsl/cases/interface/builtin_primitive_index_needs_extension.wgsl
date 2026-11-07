// expect: reject 3:18 use of '@builtin(primitive_index)' requires enabling extension 'primitive_index'
@vertex fn vs() -> @builtin(position) vec4f { return vec4f(); }
@fragment fn fs(@builtin(primitive_index) i: u32) {}
