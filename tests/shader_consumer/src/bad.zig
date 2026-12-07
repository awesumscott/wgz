//! A set with WGSL errors, built only by `zig build bad-set`: every build, SPIR-V or WGSL, must fail with the rendered diagnostics.

/// A parse error at 1:21.
pub const broken = "fn f() { let x = 1 +; }";

/// A type error.
pub const mistyped = "fn g() { let y: i32 = 1.5; }";
