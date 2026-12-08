// expect: accept
// naga: reject  the oracle's device lacks the subgroups feature (and naga refuses `enable subgroups;`)
enable subgroups;
@compute @workgroup_size(64) fn main(@builtin(subgroup_invocation_id) sid: u32, @builtin(subgroup_size) ss: u32) {
}
