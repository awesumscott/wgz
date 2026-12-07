// expect: reject 3:3 built-in cannot be used by fragment pipeline stage
@fragment fn fs() -> @location(0) vec4f {
  workgroupBarrier();
  return vec4f();
}
