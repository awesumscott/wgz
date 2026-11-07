// expect: reject 2:10 discard statement cannot be used in compute pipeline stage
fn g() { discard; }
fn h() { g(); }
@compute @workgroup_size(1) fn main() { h(); }
