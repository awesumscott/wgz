// expect: accept
@group(0) @binding(0) var<storage, read_write> s: atomic<u32>;
var<workgroup> w: atomic<i32>;
struct T { a: atomic<u32>, b: array<atomic<i32>, 4> }
@group(0) @binding(1) var<storage, read_write> t: T;
@compute @workgroup_size(1) fn main() {
 let a = atomicLoad(&s); atomicStore(&s, 1u); let b = atomicAdd(&s, 2u); let c = atomicSub(&s, 2u); let d = atomicMax(&s, 3u); let e = atomicMin(&s, 3u);
 let f = atomicAnd(&s, 3u); let g = atomicOr(&s, 3u); let h = atomicXor(&s, 3u); let i = atomicExchange(&s, 3u);
 let j = atomicCompareExchangeWeak(&s, 1u, 2u); let k = j.old_value; let l = j.exchanged;
 let m = atomicAdd(&w, 1); let n = atomicAdd(&t.a, 1u); let o = atomicLoad(&t.b[2]); let p = workgroupUniformLoad(&w);
}
