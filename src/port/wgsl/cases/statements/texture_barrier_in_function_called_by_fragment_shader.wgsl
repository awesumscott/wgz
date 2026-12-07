// expect: reject 2:10 built-in cannot be used by fragment pipeline stage
fn g() { textureBarrier(); }
fn h() { g(); }
@fragment fn fs() -> @location(0) vec4f {
  h();
  return vec4f();
}
