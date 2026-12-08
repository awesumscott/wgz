// expect: reject 7:11 'subgroupAdd' must only be called from subgroup uniform control flow
enable subgroups;
@compute @workgroup_size(64) fn main(@builtin(subgroup_invocation_id) sid: u32, @builtin(local_invocation_index) i: u32) {
  if (sid == 1u) {
    return;
  }
  let x = subgroupAdd(i);
}
