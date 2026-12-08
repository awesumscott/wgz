// expect: reject 8:13 'subgroupAdd' must only be called from subgroup uniform control flow
enable subgroups;
var<workgroup> w: u32;
@compute @workgroup_size(64) fn main(@builtin(local_invocation_index) i: u32) {
  if (i == 0u) { w = 1u; }
  workgroupBarrier();
  if (w == 1u) {
    let x = subgroupAdd(i);
  }
}
