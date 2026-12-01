// expect: reject 3:18 store type of '@builtin(position)' must be 'vec4<f32>'
struct S { @location(0) a: f32 }
@fragment fn fs(@builtin(position) s: S) {}
