// expect: accept
// global st = (0u, (0.0, 0.0, 0.0))
// run f() = 3u ; st = (3u, (7.0, 0.0, 0.0))
struct S { n: u32, data: array<f32> }
@group(0) @binding(0) var<storage, read_write> st: S;
var<private> counter: array<i32, 3>;
fn f() -> u32 {
	var x = 1;
	let q = &counter;
	*&x = 7;
	let p = &x;
	let n = arrayLength(&st.data);
	st.data[0] = f32(*p + (*q)[0]);
	st.n = n;
	return n;
}
