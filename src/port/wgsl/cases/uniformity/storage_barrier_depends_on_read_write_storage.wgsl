// expect: reject 5:17 'storageBarrier' must only be called from uniform control flow
// naga: accept  naga has no uniformity analysis
@group(0) @binding(0) var<storage, read_write> s: u32;
@compute @workgroup_size(1) fn main() {
  if (s > 0u) { storageBarrier(); }
}
