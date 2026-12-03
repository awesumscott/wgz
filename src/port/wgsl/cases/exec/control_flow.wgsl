// expect: accept
// Selections, loops with break and continue, a selection in a loop's continuing, and returns from inside (nested) loops.
// run sign_of(5) = 1
// run sign_of(-3) = -1
// run sign_of(0) = 0
// run classify((1.0, 2.0)) = 1u
// run classify((-1.0, 2.0)) = 2u
// run classify((-1.0, -2.0)) = 3u
// run classify((0.0, 0.0)) = 0u
// run find(10u, 49u) = 7
// run find(10u, 50u) = -1
// run find(2u, 4u) = -1
// run sum_odd(10u, 100u) = 25u
// run sum_odd(10u, 10u) = 9u
// run sum_odd(0u, 5u) = 0u
// run pair(10u, 12u) = (2u, 6u)
// run pair(5u, 12u) = (3u, 4u)
// run pair(4u, 12u) = (0u, 0u)
// run steps(10u) = 6u
// run steps(3u) = 3u
// run steps(0u) = 0u
// run first_set(8u) = 3u
// run first_set(1u) = 0u
// run first_set(0u) = 31u
// run halvings(10.0) = 4u
// run halvings(1.0) = 0u
// run halvings(1024.0) = 10u
fn sign_of(a: i32) -> i32 {
	if (a > 0) { return 1; } else if (a < 0) { return -1; }
	return 0;
}
fn classify(v: vec2f) -> u32 {
	var k = 0u;
	if (v.x > 0.0 && v.y > 0.0) {
		k = 1u;
	} else if (v.x < 0.0 || v.y < 0.0) {
		k = 2u;
		if (v.x < 0.0 && v.y < 0.0) { k = 3u; }
	}
	return k;
}
fn find(n: u32, want: u32) -> i32 {
	for (var i = 0u; i < n; i++) {
		if (i * i == want) { return i32(i); }
	}
	return -1;
}
fn sum_odd(n: u32, cap: u32) -> u32 {
	var s = 0u;
	for (var i = 0u; i < n; i++) {
		if (i % 2u == 0u) { continue; }
		if (s + i > cap) { break; }
		s += i;
	}
	return s;
}
fn pair(limit: u32, want: u32) -> vec2u {
	for (var i = 1u; i < limit; i++) {
		for (var j = i; j < limit; j++) {
			if (i * j == want) { return vec2u(i, j); }
		}
	}
	return vec2u(0u);
}
fn steps(n: u32) -> u32 {
	var count = 0u;
	for (var i = 0u; i < n; i = select(i + 1u, i + 3u, i > 2u && i % 2u == 1u)) {
		count += 1u;
	}
	return count;
}
fn first_set(x: u32) -> u32 {
	for (var i = 0u; ; i++) {
		if (((x >> i) & 1u) == 1u || i == 31u) { return i; }
	}
	return 99u;
}
fn halvings(x: f32) -> u32 {
	var v = x;
	var n = 0u;
	for (; v > 1.0; n++) {
		v = v * 0.5;
	}
	return n;
}
