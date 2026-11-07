// expect: accept
fn f(n: u32) -> u32 {
	var total = 0u;
	{
		let k = n + 1;
		total += k;
	}
	for (var i = 0u; i < n; i++) {
		if (i % 2u == 0u) { continue; } else if (i > 5u) { break; }
		total += i << 1u;
	}
	return total;
}
