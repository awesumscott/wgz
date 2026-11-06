// expect: accept
@group(0) @binding(0) var<storage, read_write> buf: array<u32>;
const N: u32 = 8u;
override scale: f32 = 2.0;
alias Idx = u32;
fn helper(a: u32, b: u32) -> u32 {
  var acc = 0u;
  for (var i = 0u; i < N; i++) {
    if (i == a) { continue; }
    acc += i * b;
  }
  var k = 0u;
  while (k < 4u) { k += 1u; }
  loop {
    k += 1u;
    if (k > 8u) { break; }
    continuing { acc += 1u; break if k > 10u; }
  }
  switch acc {
    case 0u, 1u: { acc = 2u; }
    case 2u { acc = 3u; }
    default: { acc = 4u; }
  }
  return acc;
}
@compute @workgroup_size(8, 1, 1) fn main(@builtin(global_invocation_id) id: vec3u) {
  let i: Idx = id.x;
  buf[i] = helper(i, 3u) + u32(scale);
  _ = buf[0];
}
