// expect: accept
// run f(2u) = 2003u
// run f(4u) = 3109u
fn f(n: u32) -> u32 {
	var total = 0u;
	for (var i = 0u; i < n; i++) {
		for (var j = 0u; j < n; j++) {
			if (j == 2u) { break; }
			if (i == 1u) { continue; }
			total += 10u * i + j + 1u;
		}
		if (i == 2u) { continue; }
		total += 1000u;
	}
	return total;
}
