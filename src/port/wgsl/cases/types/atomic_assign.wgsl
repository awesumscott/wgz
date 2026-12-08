// expect: reject 5:4 cannot assign 'u32' to 'atomic<u32>'
// naga: accept  naga does not check this
@group(0) @binding(0) var<storage, read_write> s: atomic<u32>;
@compute @workgroup_size(1) fn main() {
 s = 1u;
}
