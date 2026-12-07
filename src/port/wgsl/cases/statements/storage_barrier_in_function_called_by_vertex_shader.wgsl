// expect: reject 2:10 built-in cannot be used by vertex pipeline stage
fn g() { storageBarrier(); }
@vertex fn vs() -> @builtin(position) vec4f {
  g();
  return vec4f();
}
