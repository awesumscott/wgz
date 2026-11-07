// expect: reject 2:23 store type of '@builtin(sample_mask)' must be 'u32'
@fragment fn fs() -> @builtin(sample_mask) i32 { return 0; }
