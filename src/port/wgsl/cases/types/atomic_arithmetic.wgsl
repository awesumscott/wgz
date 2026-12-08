// expect: reject 5:10 no matching overload for 'operator + (atomic<u32>, u32)'
// naga: accept  naga does not check this
@group(0) @binding(0) var<storage, read_write> s: atomic<u32>;
@compute @workgroup_size(1) fn main() {
 let x = s + 1u;
}
