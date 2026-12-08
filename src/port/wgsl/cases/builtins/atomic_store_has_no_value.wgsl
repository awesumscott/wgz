// expect: reject 4:10 builtin function 'atomicStore' does not return a value
@group(0) @binding(0) var<storage, read_write> s: atomic<u32>;
@compute @workgroup_size(1) fn main() {
 let x = atomicStore(&s, 1u);
}
