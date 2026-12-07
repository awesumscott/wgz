// expect: accept
// The synchronization built-ins, and workgroupUniformLoad of every kind of constructible store type and through a pointer `let`.
struct S { a: u32, b: vec4f }
var<workgroup> wg: array<u32, 64>;
var<workgroup> flag: u32;
var<workgroup> s: S;
var<workgroup> m: mat2x2f;
var<workgroup> b: bool;
@group(0) @binding(0) var<storage, read_write> out: array<u32>;
@compute @workgroup_size(64) fn main(@builtin(local_invocation_index) li: u32, @builtin(workgroup_id) g: vec3u) {
  wg[li] = li;
  workgroupBarrier();
  storageBarrier();
  textureBarrier();
  let v = workgroupUniformLoad(&flag);
  let w = workgroupUniformLoad(&wg[3]);
  let p = &wg[g.x];
  let x = workgroupUniformLoad(p);
  let whole = workgroupUniformLoad(&(wg));
  let member = workgroupUniformLoad(&s.b);
  let st = workgroupUniformLoad(&s);
  let mat = workgroupUniformLoad(&m);
  let flag_b = workgroupUniformLoad(&b);
  out[li] = v + w + x + whole[li] + u32(member.x) + st.a + u32(mat[0].x) + select(0u, 1u, flag_b);
}
