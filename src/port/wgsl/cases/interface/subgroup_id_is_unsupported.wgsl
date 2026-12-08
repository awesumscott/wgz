// expect: unsupported @builtin(subgroup_id)
// naga: reject  the oracle device lacks the subgroups feature (and naga refuses `enable subgroups;`)
enable subgroups;
@compute @workgroup_size(64) fn main(@builtin(subgroup_id) s: u32) {
}
