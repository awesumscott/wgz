// expect: reject 3:26 'storageBarrier' must only be called from uniform control flow
// naga: accept  naga has no uniformity analysis
fn g(c: bool) { if (c) { storageBarrier(); } }
@compute @workgroup_size(64) fn main(@builtin(local_invocation_index) li: u32) {
  g(li == 0u);
}
