// expect: reject 6:6 T cannot be used as the type of a 'let'
// naga: accept  naga does not check this
struct T { a: atomic<u32> }
@group(0) @binding(0) var<storage, read_write> t: T;
@compute @workgroup_size(1) fn main() {
 let c = t;
}
