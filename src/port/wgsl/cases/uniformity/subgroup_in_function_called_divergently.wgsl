// expect: reject 3:30 'subgroupAdd' must only be called from subgroup uniform control flow
enable subgroups;
fn g(x: u32) -> u32 { return subgroupAdd(x); }
@compute @workgroup_size(64) fn main(@builtin(subgroup_invocation_id) sid: u32, @builtin(local_invocation_index) i: u32) {
  if (sid == 0u) {
    let a = g(i);
  }
}
