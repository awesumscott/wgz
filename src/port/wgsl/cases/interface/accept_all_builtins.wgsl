// expect: accept
@vertex fn vs(@builtin(instance_index) a: u32, @builtin(vertex_index) b: u32) -> @builtin(position) vec4f { return vec4f(); }
@fragment fn fs(@builtin(sample_index) a: u32, @builtin(sample_mask) m: u32, @builtin(front_facing) b: bool, @builtin(position) p: vec4f) -> @builtin(frag_depth) f32 { return 0.0; }
@fragment fn fs2() -> @builtin(sample_mask) u32 { return 0u; }
@compute @workgroup_size(1) fn main(@builtin(local_invocation_index) i: u32, @builtin(workgroup_id) w: vec3u, @builtin(num_workgroups) n: vec3u, @builtin(local_invocation_id) l: vec3u, @builtin(global_invocation_id) g: vec3u) {}
