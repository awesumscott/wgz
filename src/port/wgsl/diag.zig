//! Diagnostics and their text rendering (Tint's layout, prefixed with the path and a colon after the column).
const std = @import("std");
const source = @import("source.zig");

/// How serious a diagnostic is. Notes only appear attached to another diagnostic.
pub const Severity = enum { @"error", warning, note };

/// A secondary location attached to a diagnostic ("'x' previously declared here").
pub const Note = struct { span: source.Span, message: []const u8 };

/// One message about a span of the source.
pub const Diagnostic = struct {
    severity: Severity = .@"error",
    span: source.Span,
    message: []const u8,
    notes: []const Note = &.{},
};

/// What an `unsupported` diagnostic's message says after the quoted construct: valid WGSL that the front end does not handle.
pub const unsupported_suffix = " is not supported by the wgz WGSL front end";

/// The message of the `unsupported` diagnostic for `construct`, allocated from `gpa`.
pub fn unsupportedMessage(gpa: std.mem.Allocator, construct: []const u8) std.mem.Allocator.Error![]u8 {
    return std.fmt.allocPrint(gpa, "'{s}'" ++ unsupported_suffix, .{construct});
}

fn header(w: *std.Io.Writer, src: source.Source, severity: []const u8, span: source.Span, message: []const u8) std.Io.Writer.Error!void {
    const lc = source.lineCol(src.text, span.start);
    try w.print("{s}:{d}:{d}: {s}: {s}\n", .{ src.path, lc.line, lc.col, severity, message });
}

/// Writes `d` as `path:L:C: severity: message`, the source line (as is), and a caret line, then one header line per note.
/// The caret line copies the source line's tabs, pads other bytes with one space per code point, and underlines the
/// span (`^` then `~`, clipped to the end of the line, at least one mark).
pub fn render(w: *std.Io.Writer, src: source.Source, d: Diagnostic) std.Io.Writer.Error!void {
    try header(w, src, @tagName(d.severity), d.span, d.message);
    const start = @min(d.span.start, src.text.len);
    const line = source.lineAt(src.text, start).span;
    const line_text = src.text[line.start..line.end()];
    try w.writeAll(line_text);
    try w.writeByte('\n');
    for (line_text[0 .. start - line.start]) |c| {
        if (c == '\t') try w.writeByte('\t') else if (!isContinuation(c)) try w.writeByte(' ');
    }
    const stop = @min(@as(usize, d.span.end()), line.end());
    var marks: usize = 0;
    if (stop > start) for (src.text[start..stop]) |c| {
        if (!isContinuation(c)) marks += 1;
    };
    try w.writeByte('^');
    if (marks > 1) try w.splatByteAll('~', marks - 1);
    try w.writeByte('\n');
    for (d.notes) |n| try header(w, src, "note", n.span, n.message);
}

/// Renders every diagnostic of `ds` in order.
pub fn renderAll(w: *std.Io.Writer, src: source.Source, ds: []const Diagnostic) std.Io.Writer.Error!void {
    for (ds) |d| try render(w, src, d);
}

fn isContinuation(c: u8) bool {
    return c & 0xC0 == 0x80;
}

test "the unsupported message quotes the construct" {
    const m = try unsupportedMessage(std.testing.allocator, "thing");
    defer std.testing.allocator.free(m);
    try std.testing.expectEqualStrings("'thing' is not supported by the wgz WGSL front end", m);
}

test "a diagnostic with a note renders to golden text" {
    const text = "fn f() {\n\tlet i = 1;\n  let x: f32 = 1u;\n}\n";
    const src: source.Source = .{ .path = "shaders/a.wgsl", .text = text };
    const at = std.mem.indexOf(u8, text, "x: f32").?;
    const note_at = std.mem.indexOf(u8, text, "i = 1").?;
    const d: Diagnostic = .{
        .span = .{ .start = @intCast(at), .len = 1 },
        .message = "cannot initialize 'let' of type 'f32' with value of type 'u32'",
        .notes = &.{.{ .span = .{ .start = @intCast(note_at), .len = 1 }, .message = "'let i' declared here" }},
    };
    var buf: [512]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try render(&w, src, d);
    try std.testing.expectEqualStrings(
        \\shaders/a.wgsl:3:7: error: cannot initialize 'let' of type 'f32' with value of type 'u32'
        \\  let x: f32 = 1u;
        \\      ^
        \\shaders/a.wgsl:2:6: note: 'let i' declared here
        \\
    , w.buffered());
}

test "carets copy tabs, count code points, underline the span and clip at the line end" {
    const src: source.Source = .{ .path = "p", .text = "\tcé=abc\nnext" };
    var buf: [256]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    // Span over "abc\nnext" starting at 'a' (byte offset 5): clipped to "abc".
    try render(&w, src, .{ .severity = .warning, .span = .{ .start = 5, .len = 20 }, .message = "m" });
    try std.testing.expectEqualStrings("p:1:6: warning: m\n\tcé=abc\n\t   ^~~\n", w.buffered());
}

test "a zero-length span at the end of the text is one caret" {
    const src: source.Source = .{ .path = "p", .text = "ab" };
    var buf: [64]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try renderAll(&w, src, &.{.{ .span = .{ .start = 9, .len = 0 }, .message = "eof" }});
    try std.testing.expectEqualStrings("p:1:3: error: eof\nab\n  ^\n", w.buffered());
}
