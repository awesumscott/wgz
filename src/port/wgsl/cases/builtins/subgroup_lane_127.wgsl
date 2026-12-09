// expect: accept
// naga: reject  the oracle's device lacks the subgroups feature (and naga refuses `enable subgroups;`)
enable subgroups;
@compute @workgroup_size(1) fn main() {
  let a = subgroupBroadcast(1u, 127u) + subgroupShuffle(1u, 127u) + subgroupShuffleUp(1u, 127u) + subgroupShuffleDown(1u, 127u) + subgroupShuffleXor(1u, 127u);
}
