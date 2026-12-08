// expect: reject 3:22 no matching call to 'atomicAdd(ptr<function, u32, read_write>, u32)'
@compute @workgroup_size(1) fn main() {
 var v = 1u; let x = atomicAdd(&v, 1u);
}
