// expect: reject 5:6 atomic<u32> cannot be used as the type of a 'let'
// naga: accept  naga does not check this
@group(0) @binding(0) var<storage, read_write> s: atomic<u32>;
@compute @workgroup_size(1) fn main() {
 let x = s;
}
