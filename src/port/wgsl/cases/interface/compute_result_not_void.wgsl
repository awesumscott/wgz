// expect: reject 2:29 missing entry point IO attribute on return type
@compute @workgroup_size(1) fn main() -> f32 { return 1.0; }
