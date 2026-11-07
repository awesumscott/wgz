// expect: accept
fn f(n: u32) -> u32 {
  var total = 0u;
  var flag = true;
  if (flag) { total += 1u; }
  if (n > 1u && flag) { total += 2u; } else if (n == 0u) { total += 3u; } else { total += 4u; }
  for (var i = 0u; i < n; i++) {
    if (i == 2u) { continue; }
    if (i == 4u) { break; }
    total += i;
  }
  for (var j = 0; j < 3; j = j + 1) { total += 1u; }
  for (;;) {
    total += 1u;
    if (total > 10u) { break; }
  }
  for (var k = 0u; ; k++) {
    if (k > 3u) { break; }
  }
  var m = 0;
  for (m = 1; m < 3; m += 1) { }
  for (let q = 1; m < q; ) { m++; }
  return total;
}
