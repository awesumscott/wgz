//! A set with a WGSL error, built only by `zig build bad-set`: the SPIR-V build must fail with the rendered diagnostic.

/// A parse error at 1:21.
pub const broken = "fn f() { let x = 1 +; }";
