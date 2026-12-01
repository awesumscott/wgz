// expect: reject 4:11 no matching overload for 'operator + (u32, i32)'
fn f() {
	{
		let a = 1u + 1i;
	}
}
