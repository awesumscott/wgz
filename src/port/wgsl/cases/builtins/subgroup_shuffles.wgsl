// expect: accept
// naga: reject  the oracle's device lacks the subgroups feature (and naga refuses `enable subgroups;`)
enable subgroups;
@group(0) @binding(0) var<storage, read_write> out: array<u32>;
@compute @workgroup_size(64) fn main(@builtin(local_invocation_index) i: u32, @builtin(subgroup_invocation_id) sid: u32) {
  out[i] = subgroupShuffle(i, sid ^ 1u) + subgroupShuffleXor(i, 2u) + subgroupShuffleUp(i, 1u) + subgroupShuffleDown(i, 1);
  out[i + 64u] = subgroupBroadcast(i, 3u) + subgroupBroadcast(i, 0);
  out[i + 128u] = u32(subgroupShuffle(vec2f(1.0, 2.0), sid).y);
}
