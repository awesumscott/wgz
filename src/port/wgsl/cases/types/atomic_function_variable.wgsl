// expect: reject 3:9 function-scope 'var' must have a constructible type
@compute @workgroup_size(1) fn main() {
 var a: atomic<u32>;
}
