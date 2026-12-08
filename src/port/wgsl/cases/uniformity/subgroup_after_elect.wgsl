// expect: reject 5:13 'subgroupAdd' must only be called from subgroup uniform control flow
enable subgroups;
@compute @workgroup_size(64) fn main() {
  if (subgroupElect()) {
    let x = subgroupAdd(1u);
  }
}
