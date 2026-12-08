// expect: unsupported @builtin(num_subgroups)
// naga: reject  the oracle device lacks the subgroups feature (and naga refuses `enable subgroups;`)
enable subgroups;
@compute @workgroup_size(64) fn main(@builtin(num_subgroups) s: u32) {
}
