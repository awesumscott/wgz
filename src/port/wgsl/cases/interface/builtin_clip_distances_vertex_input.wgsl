// expect: reject 3:16 '@builtin(clip_distances)' cannot be used for vertex shader input
enable clip_distances;
@vertex fn vs(@builtin(clip_distances) d: array<f32, 2>) -> @builtin(position) vec4f { return vec4f(); }
