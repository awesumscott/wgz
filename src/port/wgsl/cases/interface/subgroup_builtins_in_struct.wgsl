// expect: accept
// naga: reject  the oracle's device lacks the subgroups feature (and naga refuses `enable subgroups;`)
enable subgroups;
struct In { @builtin(subgroup_invocation_id) sid: u32, @builtin(subgroup_size) ss: u32, @builtin(position) p: vec4f }
@fragment fn fs(in: In) -> @location(0) vec4f { return vec4f(f32(in.sid + in.ss)) + in.p; }
