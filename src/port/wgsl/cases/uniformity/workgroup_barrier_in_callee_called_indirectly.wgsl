// expect: reject 3:10 'workgroupBarrier' must only be called from uniform control flow
// naga: accept  naga has no uniformity analysis
fn g() { workgroupBarrier(); }
fn h() { g(); }
@compute @workgroup_size(64) fn main(@builtin(local_invocation_index) li: u32) {
  if (li == 0u) { h(); }
}
