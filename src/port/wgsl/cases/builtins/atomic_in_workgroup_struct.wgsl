// expect: accept
struct T { a: atomic<u32>, b: u32 }
var<workgroup> t: T;
@compute @workgroup_size(1) fn main() {
 atomicStore(&t.a, 1u);
 let z = t.b;
}
