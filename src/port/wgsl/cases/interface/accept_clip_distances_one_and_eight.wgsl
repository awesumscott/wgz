// expect: accept
enable clip_distances;
struct A { @builtin(position) p: vec4f, @builtin(clip_distances) d: array<f32, 1> }
struct B { @builtin(clip_distances) d: array<f32, 8>, @builtin(position) p: vec4f, @location(0) c: vec4f }
@vertex fn a() -> A { return A(vec4f(), array(0.5)); }
@vertex fn b(@builtin(vertex_index) i: u32) -> B { var o: B; o.d[7] = f32(i); o.d[0] = -1.0; return o; }
