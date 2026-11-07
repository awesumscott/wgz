// expect: reject 2:21 store type of '@builtin(position)' must be 'vec4<f32>'
@vertex fn vs() -> @builtin(position) vec3f { return vec3f(); }
