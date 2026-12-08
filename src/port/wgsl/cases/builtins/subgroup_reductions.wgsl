// expect: accept
// naga: reject  the oracle's device lacks the subgroups feature (and naga refuses `enable subgroups;`)
enable subgroups;
@group(0) @binding(0) var<storage, read_write> out: array<u32>;
@compute @workgroup_size(64) fn main(@builtin(local_invocation_index) i: u32) {
  let a = subgroupAdd(i);
  let b = subgroupMul(1.5);
  let c = subgroupMin(vec3<i32>(1, 2, 3));
  let d = subgroupMax(vec4f(1, 2, 3, 4));
  let e = subgroupAnd(i);
  let f = subgroupOr(vec2<u32>(i, 1));
  let g = subgroupXor(-1);
  let h = subgroupBroadcastFirst(vec3u(i));
  let k = subgroupAll(i == 0u);
  let l = subgroupAny(true);
  let m = subgroupElect();
  let n = subgroupBallot(k);
  out[0] = a + e + f.x + u32(g) + h.x + n.x;
  out[1] = u32(b) + u32(c.x) + u32(d.x) + select(0u, 1u, k && l && m);
}
