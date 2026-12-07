// expect: reject 5:3 'workgroupBarrier' must only be called from uniform control flow
// naga: accept  naga has no uniformity analysis
@compute @workgroup_size(4) fn main(@builtin(local_invocation_index) li: u32) {
  if (li == 0u) { return; }
  workgroupBarrier();
}
