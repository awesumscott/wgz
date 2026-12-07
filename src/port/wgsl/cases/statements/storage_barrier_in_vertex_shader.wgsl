// expect: reject 3:3 built-in cannot be used by vertex pipeline stage
@vertex fn vs() -> @builtin(position) vec4f {
  storageBarrier();
  return vec4f();
}
