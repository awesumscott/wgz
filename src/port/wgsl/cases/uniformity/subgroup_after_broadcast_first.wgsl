// expect: reject 5:13 'subgroupAdd' must only be called from subgroup uniform control flow
enable subgroups;
@compute @workgroup_size(64) fn main(@builtin(local_invocation_index) i: u32) {
  if (subgroupBroadcastFirst(i) == 0u) {
    let x = subgroupAdd(1u);
  }
}
