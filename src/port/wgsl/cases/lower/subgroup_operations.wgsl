// expect: accept
// naga: reject  the oracle device lacks the subgroups feature (and naga refuses `enable subgroups;`)
enable subgroups;
@group(0) @binding(0) var<storage, read_write> out: array<u32>;
@compute @workgroup_size(64) fn main(@builtin(local_invocation_index) i: u32, @builtin(subgroup_invocation_id) sid: u32, @builtin(subgroup_size) ss: u32) {
  let f = f32(i);
  let v = vec2i(i32(i), -1);
  out[0] = subgroupAdd(i) + subgroupMul(i) + subgroupMin(i) + subgroupMax(i) + subgroupAnd(i) + subgroupOr(i) + subgroupXor(i);
  out[1] = u32(subgroupAdd(f)) + u32(subgroupMul(f)) + u32(subgroupMin(f)) + u32(subgroupMax(f));
  out[2] = u32(subgroupMin(v).x) + u32(subgroupMax(v).y) + u32(subgroupAdd(v).x);
  out[3] = subgroupInclusiveAdd(i) + subgroupExclusiveAdd(i) + subgroupInclusiveMul(i) + subgroupExclusiveMul(i);
  let all = subgroupAll(i < 100u);
  let any = subgroupAny(sid == 1u);
  let first = subgroupElect();
  out[4] = subgroupBallot(sid < 3u).x + select(0u, 1u, all && any && first);
  out[5] = subgroupBroadcastFirst(i) + subgroupBroadcast(i, 2u) + subgroupShuffle(i, sid) + subgroupShuffleXor(i, 1u) + subgroupShuffleUp(i, 1u) + subgroupShuffleDown(i, 2);
  out[6] = ss + quadBroadcast(i, 1) + quadSwapX(i) + quadSwapY(i) + quadSwapDiagonal(i);
}
@fragment fn fs(@builtin(subgroup_invocation_id) sid: u32, @builtin(position) p: vec4f) -> @location(0) vec4f {
  return vec4f(f32(sid), quadSwapX(p.x), subgroupMax(p.y), subgroupAdd(vec2f(p.z, p.w)).x);
}
