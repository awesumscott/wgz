// expect: accept
// naga: reject  the oracle's device lacks the subgroups feature (and naga refuses `enable subgroups;`)
enable subgroups;
@group(0) @binding(0) var<storage, read_write> out: array<u32>;
@compute @workgroup_size(8, 8) fn main(@builtin(local_invocation_index) i: u32) {
  out[i] = quadBroadcast(i, 0u) + quadBroadcast(i, 3) + quadSwapX(i) + quadSwapY(i) + quadSwapDiagonal(i);
}
@fragment fn fs(@builtin(position) p: vec4f) -> @location(0) vec4f {
  return vec4f(quadSwapX(p.x), quadSwapY(p.y), quadSwapDiagonal(p.z), quadBroadcast(p.w, 2u));
}
