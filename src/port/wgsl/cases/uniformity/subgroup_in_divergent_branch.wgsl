// expect: reject 5:13 'subgroupAdd' must only be called from subgroup uniform control flow
enable subgroups;
@compute @workgroup_size(64) fn main(@builtin(subgroup_invocation_id) sid: u32, @builtin(local_invocation_index) i: u32) {
  if (sid == 0u) {
    let x = subgroupAdd(i);
  }
}
