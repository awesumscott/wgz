// expect: accept
// naga: reject  the oracle's device lacks the subgroups feature (and naga refuses `enable subgroups;`)
enable subgroups;
fn g(x: u32) -> u32 { return subgroupAdd(x); }
@compute @workgroup_size(64) fn main(@builtin(local_invocation_index) i: u32) {
  let a = g(i);
}
