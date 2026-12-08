// expect: accept
enable clip_distances;
struct VO { @builtin(position) p: vec4f, @builtin(clip_distances) d: array<f32, 2> }
@vertex fn vs() -> VO { return VO(); }
