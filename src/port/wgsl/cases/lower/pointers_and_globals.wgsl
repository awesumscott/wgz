// expect: accept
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
