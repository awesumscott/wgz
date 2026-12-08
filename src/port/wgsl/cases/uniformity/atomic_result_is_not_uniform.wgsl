// expect: reject 5:30 'workgroupBarrier' must only be called from uniform control flow
// naga: accept  naga does not check this
@group(0) @binding(0) var<storage, read_write> s: atomic<u32>;
@compute @workgroup_size(2) fn main() {
 if (atomicLoad(&s) == 0u) { workgroupBarrier(); }
}
