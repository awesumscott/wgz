// expect: reject 2:18 store type of '@builtin(position)' must be 'vec4<f32>'
@fragment fn fs(@builtin(position) p: vec3f) {}
