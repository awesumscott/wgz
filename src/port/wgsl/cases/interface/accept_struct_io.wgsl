// expect: accept
struct In { @builtin(position) p: vec4f, @location(0) uv: vec2f, @builtin(front_facing) front: bool }
struct Out { @location(0) color: vec4f, @builtin(frag_depth) depth: f32 }
@fragment fn fs(i: In, @builtin(sample_index) s: u32) -> Out { return Out(); }
