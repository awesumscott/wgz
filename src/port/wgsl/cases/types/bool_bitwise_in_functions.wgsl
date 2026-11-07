// expect: accept
fn f(d: bool) {
	let a = true | false;
	let b = d & d;
	let c = d & true;
	let e = vec2(true, false) | vec2(true, true);
}
