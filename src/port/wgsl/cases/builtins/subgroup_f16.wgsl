// expect: accept
// tint: reject  the oracle device lacks shader-f16
// naga: reject  the oracle device lacks the subgroups feature (and naga refuses `enable subgroups;`)
enable f16;
enable subgroups;
@group(0) @binding(0) var<storage, read_write> out: array<f16>;
@compute @workgroup_size(64) fn main(@builtin(local_invocation_index) i: u32, @builtin(subgroup_invocation_id) sid: u32) {
  out[i] = subgroupAdd(1h) + subgroupShuffle(vec2h(1h), sid).y + subgroupExclusiveAdd(2.0h);
}
