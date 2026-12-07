// expect: reject 5:5 'workgroupBarrier' must only be called from uniform control flow
// naga: accept  naga has no uniformity analysis
@compute @workgroup_size(64) fn main(@builtin(local_invocation_index) li: u32) {
  if (li > 3u) {
    workgroupBarrier();
  }
}
