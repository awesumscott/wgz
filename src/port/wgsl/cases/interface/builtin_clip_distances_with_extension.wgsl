// expect: unsupported @builtin(clip_distances)
// naga: reject  the oracle device lacks clip-distances
// tint: reject  the oracle device lacks clip-distances
enable clip_distances;
struct VO { @builtin(position) p: vec4f, @builtin(clip_distances) d: array<f32, 2> }
@vertex fn vs() -> VO { return VO(); }
