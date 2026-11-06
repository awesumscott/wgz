//! Source text addressing for the WGSL front end: byte-offset spans, and line and column computed on demand.
//! Lines split on WGSL's line breaks; columns are 1-based UTF-8 bytes (what Tint prints).
const std = @import("std");

/// A source file: its path (for diagnostics) and its text. Borrowed; must outlive everything that holds spans into it.
pub const Source = struct { path: []const u8, text: []const u8 };

/// A byte range of the source text.
pub const Span = struct {
    start: u32,
    len: u32,

    /// One past the last byte.
    pub fn end(self: Span) u32 {
        return self.start + self.len;
    }
};

/// A 1-based line and 1-based byte column.
pub const LineCol = struct { line: u32, col: u32 };

/// Length in bytes of the line break starting at `text[i]` (`\n`, `\r\n`, `\r`, `\v`, `\f`, U+0085, U+2028, U+2029), or 0 when there is none.
pub fn lineBreakLen(text: []const u8, i: usize) u3 {
    if (i >= text.len) return 0;
    switch (text[i]) {
        '\n', 0x0B, 0x0C => return 1,
        '\r' => return if (i + 1 < text.len and text[i + 1] == '\n') 2 else 1,
        0xC2 => return if (i + 1 < text.len and text[i + 1] == 0x85) 2 else 0,
        0xE2 => return if (i + 2 < text.len and text[i + 1] == 0x80 and (text[i + 2] == 0xA8 or text[i + 2] == 0xA9)) 3 else 0,
        else => return 0,
    }
}

/// The line containing `offset` (clamped to the text length), without its line break, plus its 1-based number.
/// An offset inside a multi-byte break (between `\r` and `\n`) belongs to the line that break ends.
pub fn lineAt(text: []const u8, offset: usize) struct { span: Span, number: u32 } {
    const target = @min(offset, text.len);
    var line: u32 = 1;
    var start: usize = 0;
    var i: usize = 0;
    while (i < target) {
        const n = lineBreakLen(text, i);
        if (n == 0) {
            i += 1;
        } else if (i + n <= target) {
            i += n;
            line += 1;
            start = i;
        } else break;
    }
    var stop = start;
    while (stop < text.len and lineBreakLen(text, stop) == 0) stop += 1;
    return .{ .span = .{ .start = @intCast(start), .len = @intCast(stop - start) }, .number = line };
}

/// Line and byte column of `offset`.
pub fn lineCol(text: []const u8, offset: usize) LineCol {
    const l = lineAt(text, offset);
    return .{ .line = l.number, .col = @as(u32, @intCast(@min(offset, text.len) - l.span.start)) + 1 };
}

/// Where Tint reports an error at the end of the text: the end, or the start of the final line break when the text ends with one
/// (`const x = 1\n` reports at column 12 of line 1, not at line 2).
pub fn errorEnd(text: []const u8) u32 {
    for ([_]usize{ 3, 2, 1 }) |n| {
        if (text.len >= n and lineBreakLen(text, text.len - n) == n) return @intCast(text.len - n);
    }
    return @intCast(text.len);
}

test "an error at the end of the text sits before the final line break" {
    try std.testing.expectEqual(@as(u32, 0), errorEnd(""));
    try std.testing.expectEqual(@as(u32, 3), errorEnd("abc"));
    for ([_][]const u8{ "\n", "\r\n", "\r", "\x0B", "\x0C", "\u{85}", "\u{2028}", "\u{2029}" }) |b| {
        var buf: [16]u8 = undefined;
        const text = std.fmt.bufPrint(&buf, "abc{s}", .{b}) catch unreachable;
        try std.testing.expectEqual(@as(u32, 3), errorEnd(text));
    }
    // Only one break is backed over, and a break in the middle is not the end.
    try std.testing.expectEqual(@as(u32, 4), errorEnd("abc\n\n"));
    try std.testing.expectEqual(@as(u32, 5), errorEnd("a\nb  \n"));
    try std.testing.expectEqual(@as(u32, 4), errorEnd("a\nb "));
}

test "every line break form starts a new line" {
    const breaks = [_][]const u8{ "\n", "\r\n", "\r", "\x0B", "\x0C", "\u{85}", "\u{2028}", "\u{2029}" };
    for (breaks) |b| {
        var buf: [16]u8 = undefined;
        const text = std.fmt.bufPrint(&buf, "ab{s}cd", .{b}) catch unreachable;
        try std.testing.expectEqual(LineCol{ .line = 1, .col = 2 }, lineCol(text, 1));
        try std.testing.expectEqual(LineCol{ .line = 2, .col = 1 }, lineCol(text, 2 + b.len));
        try std.testing.expectEqual(LineCol{ .line = 2, .col = 2 }, lineCol(text, 3 + b.len));
        try std.testing.expectEqual(@as(u3, @intCast(b.len)), lineBreakLen(text, 2));
    }
}

test "CRLF is one break and an offset between its bytes stays on the first line" {
    const text = "a\r\nb\r\n\r\nc";
    try std.testing.expectEqual(LineCol{ .line = 1, .col = 3 }, lineCol(text, 2));
    try std.testing.expectEqual(LineCol{ .line = 2, .col = 1 }, lineCol(text, 3));
    try std.testing.expectEqual(@as(u32, 3), lineCol(text, 6).line);
    try std.testing.expectEqual(@as(u32, 4), lineCol(text, 8).line);
}

test "near-miss break prefixes are not breaks" {
    try std.testing.expectEqual(@as(u3, 0), lineBreakLen("\xC2a", 0));
    try std.testing.expectEqual(@as(u3, 0), lineBreakLen("\xE2\x80\xA7", 0));
    try std.testing.expectEqual(@as(u3, 0), lineBreakLen("\xE2\x80", 0));
    try std.testing.expectEqual(@as(u3, 0), lineBreakLen("\xC2", 0));
    try std.testing.expectEqual(@as(u3, 0), lineBreakLen("x", 5));
    try std.testing.expectEqual(@as(u3, 1), lineBreakLen("\r", 0));
}

test "columns count bytes over multi-byte text" {
    // "é" is 2 bytes, "€" 3, "😀" 4.
    const text = "x\né€😀y";
    try std.testing.expectEqual(LineCol{ .line = 2, .col = 1 }, lineCol(text, 2));
    try std.testing.expectEqual(LineCol{ .line = 2, .col = 3 }, lineCol(text, 4));
    try std.testing.expectEqual(LineCol{ .line = 2, .col = 6 }, lineCol(text, 7));
    try std.testing.expectEqual(LineCol{ .line = 2, .col = 10 }, lineCol(text, 11));
}

test "lineAt excludes the break and clamps past the end" {
    const text = "ab\r\ncd";
    const first = lineAt(text, 1);
    try std.testing.expectEqual(Span{ .start = 0, .len = 2 }, first.span);
    try std.testing.expectEqual(@as(u32, 2), first.span.end());
    const last = lineAt(text, 999);
    try std.testing.expectEqual(Span{ .start = 4, .len = 2 }, last.span);
    try std.testing.expectEqual(@as(u32, 2), last.number);
    try std.testing.expectEqual(LineCol{ .line = 1, .col = 1 }, lineCol("", 0));
}
