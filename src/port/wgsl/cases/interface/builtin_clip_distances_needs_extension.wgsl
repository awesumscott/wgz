// expect: reject 2:18 use of '@builtin(clip_distances)' requires enabling extension 'clip_distances'
@fragment fn fs(@builtin(clip_distances) i: array<f32, 2>) {}
