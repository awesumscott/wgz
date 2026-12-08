// expect: accept
@group(0) @binding(0) var<storage, read_write> s: atomic<u32>;
@fragment fn fs() -> @location(0) vec4f { atomicAdd(&s, 1u); return vec4f(); }

