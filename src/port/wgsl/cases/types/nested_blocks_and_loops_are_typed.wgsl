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
	while (total < 100u) { total = total * 2u; }
	loop {
		total -= 1u;
		if (total == 0u) { break; }
		continuing { total += 0u; break if total > 3u; }
	}
	switch total {
		case 1u, 2u: { total = 3u; }
		default: { total = ~total; }
	}
	return total;
}
