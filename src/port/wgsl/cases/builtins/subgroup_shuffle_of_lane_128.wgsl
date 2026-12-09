// expect: reject 4:31 the sourceLaneIndex argument of subgroupShuffle must be less than 128
enable subgroups;
@compute @workgroup_size(1) fn main() {
  let a = subgroupShuffle(1i, 128u);
}
