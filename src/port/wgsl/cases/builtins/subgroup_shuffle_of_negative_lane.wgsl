// expect: reject 4:31 the sourceLaneIndex argument of subgroupShuffle must be greater than or equal to zero
enable subgroups;
@compute @workgroup_size(1) fn main() {
  let a = subgroupShuffle(1i, -1i);
}
