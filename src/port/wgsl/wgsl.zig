//! WGSL front end (see docs/design/wgsl-front-end.md). Test root for every file of the front end.
const std = @import("std");

/// Source text, spans and line/column computation.
pub const source = @import("source.zig");
/// Diagnostics and their rendering.
pub const diag = @import("diag.zig");
/// Tokens.
pub const lexer = @import("lexer.zig");
/// Template list discovery.
pub const templates = @import("templates.zig");
/// Syntax tree.
pub const ast = @import("ast.zig");
/// Parser.
pub const parser = @import("parser.zig");
/// A source file: path and text.
pub const Source = source.Source;
/// One diagnostic.
pub const Diagnostic = diag.Diagnostic;

test {
    std.testing.refAllDecls(@This());
    _ = @import("parser_tests.zig");
    _ = @import("corpus_tests.zig");
    _ = @import("nocrash_tests.zig");
}
