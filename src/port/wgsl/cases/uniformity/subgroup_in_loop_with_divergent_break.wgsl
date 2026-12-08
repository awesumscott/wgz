// expect: reject 6:13 'subgroupAdd' must only be called from subgroup uniform control flow
enable subgroups;
@compute @workgroup_size(64) fn main(@builtin(subgroup_invocation_id) sid: u32) {
  for (var k = 0u; k < 4u; k++) {
    if (sid == k) { break; }
    let x = subgroupAdd(1u);
  }
}
