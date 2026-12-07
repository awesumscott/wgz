// expect: accept
// workgroupUniformLoad's result is uniform though the memory was written non-uniformly; control flow is uniform again after an
// if, and after a loop whose non-uniform break leaves it; an index from a uniform built-in or parameter is uniform; a parameter
// the barrier does not depend on may be non-uniform.
var<workgroup> x: u32;
var<workgroup> wg: array<u32, 64>;
fn g(i: u32) -> u32 { return workgroupUniformLoad(&wg[i]); }
fn h(unused: u32) { workgroupBarrier(); }
@compute @workgroup_size(64) fn main(@builtin(local_invocation_index) li: u32, @builtin(workgroup_id) w: vec3u) {
  x = li;
  if (workgroupUniformLoad(&x) > 0u) { workgroupBarrier(); }
  if (li == 0u) { x = 1u; }
  storageBarrier();
  for (var i = 0u; i < 4u; i++) {
    if (li == i) { break; }
  }
  textureBarrier();
  let a = g(w.x);
  h(li);
  let p = &wg[w.y];
  let b = workgroupUniformLoad(p);
}
