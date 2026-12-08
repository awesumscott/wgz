// expect: reject 4:21 store type of '@builtin(position)' must be 'vec4<f32>'
// tint: reject  the oracle device lacks shader-f16
enable f16;
@vertex fn vs() -> @builtin(position) vec4h { return vec4h(); }
