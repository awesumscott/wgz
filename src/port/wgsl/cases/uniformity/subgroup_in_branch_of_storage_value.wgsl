// expect: reject 6:13 'subgroupAdd' must only be called from subgroup uniform control flow
enable subgroups;
@group(0) @binding(0) var<storage, read_write> b: array<u32>;
@compute @workgroup_size(64) fn main(@builtin(local_invocation_index) i: u32) {
  if (b[0] == 0u) {
    let x = subgroupAdd(i);
  }
}
