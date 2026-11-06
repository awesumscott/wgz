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
/// Conformance case headers and their check.
pub const case = @import("case.zig");
/// A source file: path and text.
pub const Source = source.Source;
/// One diagnostic.
pub const Diagnostic = diag.Diagnostic;

/// What `compile` produced. The diagnostics are allocated in an arena the result owns.
pub const Result = struct {
    arena: std.heap.ArenaAllocator,
    /// Empty when the source is accepted. The parser stops at its first error, so there is at most one so far.
    diagnostics: []const Diagnostic,

    /// Frees the diagnostics.
    pub fn deinit(self: *Result) void {
        self.arena.deinit();
    }

    /// Writes every diagnostic as `diag.render` does. `src` is the source `compile` was given.
    pub fn render(self: Result, w: *std.Io.Writer, src: Source) std.Io.Writer.Error!void {
        try diag.renderAll(w, src, self.diagnostics);
    }
};

/// Runs the front end over `src` (parsing so far; each later phase adds its checks here). Bad input never makes it
/// return an error or panic. `src.text` must outlive the result's use of spans into it.
pub fn compile(gpa: std.mem.Allocator, src: Source) error{OutOfMemory}!Result {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    errdefer arena.deinit();
    const parsed = try parser.parse(arena.allocator(), src.text);
    const diagnostics: []const Diagnostic = if (parsed.diagnostic) |d| try arena.allocator().dupe(Diagnostic, &.{d}) else &.{};
    return .{ .arena = arena, .diagnostics = diagnostics };
}

test "compile accepts a module and reports the first parse error with its rendering" {
    var ok = try compile(std.testing.allocator, .{ .path = "a.wgsl", .text = "fn f() {}" });
    defer ok.deinit();
    try std.testing.expectEqual(@as(usize, 0), ok.diagnostics.len);

    const src: Source = .{ .path = "a.wgsl", .text = "fn f() { let x = 1 +; }" };
    var bad = try compile(std.testing.allocator, src);
    defer bad.deinit();
    try std.testing.expectEqual(@as(usize, 1), bad.diagnostics.len);
    var buf: [256]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try bad.render(&w, src);
    try std.testing.expectEqualStrings("a.wgsl:1:21: error: unable to parse right side of + expression\nfn f() { let x = 1 +; }\n                    ^\n", w.buffered());
}

test "compile frees what it allocated when an allocation fails" {
    var fail_at: usize = 0;
    while (true) : (fail_at += 1) {
        var failing: std.testing.FailingAllocator = .init(std.testing.allocator, .{ .fail_index = fail_at });
        var result = compile(failing.allocator(), .{ .path = "a.wgsl", .text = "fn f() { let x = 1 +; }" }) catch |e| {
            try std.testing.expectEqual(error.OutOfMemory, e);
            continue;
        };
        result.deinit();
        break;
    }
    try std.testing.expect(fail_at > 0);
}

test {
    std.testing.refAllDecls(@This());
    _ = @import("parser_tests.zig");
    _ = @import("corpus_tests.zig");
    _ = @import("nocrash_tests.zig");
    _ = @import("case_tests.zig");
}
