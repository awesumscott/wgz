// expect: accept
// run sum(5u) = 7u
// run sum(30u) = 102u
fn sum(n: u32) -> u32 {
	var total = 0u;
	for (var i = 0u; i < n; i++) {
		if (i == 3u) { continue; }
		if (total > 100u) { break; }
		total += i;
	}
	return total;
}
