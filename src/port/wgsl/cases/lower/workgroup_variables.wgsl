// expect: accept
// global w = (1u, 2u, 3u, 4u)
// run fill(7u) = 5u ; w = (1u, 2u, 3u, 8u) ; sum = 8u
// run pick(2u) = 3u
// run pick(9u) = 4u
// run pick_signed(-1) = 4u
var<workgroup> w: array<u32, 4>;
var<workgroup> sum: u32;
fn fill(i: u32) -> u32 {
	let before = w[i % 4u];
	w[i % 4u] = i + 1u;
	sum += w[3u];
	return before + sum - w[3u] + 1u;
}
fn pick(i: u32) -> u32 { return w[i]; }
fn pick_signed(i: i32) -> u32 { return w[i]; }
@compute @workgroup_size(4) fn cs(@builtin(local_invocation_index) i: u32) {
	let r = fill(i) + pick(i);
}
