// expect: accept
// tint: reject  Tint has no 64-bit integers
enable wgz_shader_int64, wgz_shader_int64_atomics;
struct R { a: atomic<i64>, b: atomic<u64>, c: array<atomic<u64>, 2> }
@group(0) @binding(0) var<storage, read_write> r: R;
@group(0) @binding(1) var<storage, read_write> total: atomic<i64>;
var<workgroup> w: atomic<u64>;
var<workgroup> x: array<atomic<i64>, 2>;
@compute @workgroup_size(4) fn main(@builtin(local_invocation_index) i: u32) {
  atomicStore(&r.a, 5li);
  let l = atomicLoad(&r.b);
  atomicAdd(&r.a, 1li);
  atomicSub(&r.b, 1lu);
  atomicMax(&r.a, -3li);
  atomicMin(&r.b, 9lu);
  atomicAnd(&r.c[1], 255lu);
  atomicOr(&r.a, 1li);
  atomicXor(&r.b, l);
  let e = atomicExchange(&total, 4li);
  atomicCompareExchangeWeak(&r.a, 1li, 2li);
  atomicAdd(&w, 2lu);
  workgroupBarrier();
  atomicAdd(&x[i % 2u], atomicLoad(&x[0]));
  let u = workgroupUniformLoad(&w);
}
