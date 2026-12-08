// expect: reject 3:18 '@builtin(clip_distances)' cannot be used for fragment shader input
enable clip_distances;
@fragment fn fs(@builtin(clip_distances) d: array<f32, 2>) -> @location(0) vec4f { return vec4f(); }
