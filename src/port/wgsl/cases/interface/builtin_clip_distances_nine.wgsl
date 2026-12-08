// expect: reject 3:43 store type of '@builtin(clip_distances)' must be 'array<f32, N>' (N <= 8)
enable clip_distances;
struct VO { @builtin(position) p: vec4f, @builtin(clip_distances) d: array<f32, 9> }
@vertex fn vs() -> VO { return VO(); }
