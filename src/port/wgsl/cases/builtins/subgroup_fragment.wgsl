// expect: accept
// naga: reject  the oracle's device lacks the subgroups feature (and naga refuses `enable subgroups;`)
enable subgroups;
@fragment fn fs(@builtin(subgroup_invocation_id) sid: u32, @builtin(subgroup_size) ss: u32) -> @location(0) vec4f {
  return vec4f(f32(subgroupAdd(sid)), f32(ss), f32(subgroupBallot(true).x), 0);
}
