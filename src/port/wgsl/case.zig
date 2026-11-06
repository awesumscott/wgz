//! Conformance case files (`cases/<phase>/<name>.wgsl`): the header comments that say what the front end and the two
//! oracles (Tint, naga) must answer, and the check of a compile against them. The test runner (`case_tests.zig`) and
//! the oracle comparator (`tools/wgsl_oracle.zig`) read headers through the same parser.
//!
//! ```
//! // expect: reject 2:7 cannot initialize 'let' of type 'f32' with value of type 'u32'
//! // naga: accept        (only when an oracle differs from `expect`; free text after the verdict says why)
//! ```
//!
//! `expect` is `accept`, `reject L:C first-line-of-message` (1-based line, byte column, as Tint prints them) or
//! `unsupported <construct>`. The header is the file's leading run of `//` lines; other comment lines in it are ignored.
const std = @import("std");
const diag = @import("diag.zig");
const source = @import("source.zig");

/// The oracles a case is measured against.
pub const Oracle = enum { naga, tint };

/// Where a rejection must be reported and what it must say (first line of the message).
pub const Reject = struct { line: u32, col: u32, message: []const u8 };

/// What the front end must answer.
pub const Expect = union(enum) {
    accept,
    reject: Reject,
    /// The construct named in the `unsupported` diagnostic (`diag.unsupportedMessage`).
    unsupported: []const u8,
};

/// A parsed case header. Slices point into the text it was parsed from.
pub const Header = struct {
    expect: Expect,
    /// `// naga: accept|reject`: this oracle's verdict when it differs from the one `expect` implies.
    naga: ?bool = null,
    /// `// tint: accept|reject`, likewise.
    tint: ?bool = null,

    /// Whether `oracle` must accept the file: its override if there is one, else `expect` (an `unsupported` construct is valid WGSL).
    pub fn oracleAccepts(h: Header, oracle: Oracle) bool {
        const over = switch (oracle) {
            .naga => h.naga,
            .tint => h.tint,
        };
        return over orelse (h.expect != .reject);
    }
};

/// Why a header could not be read.
pub const HeaderError = error{ MissingExpect, DuplicateKey, BadExpect, BadVerdict };

fn verdictWord(rest: []const u8) HeaderError!bool {
    const word = rest[0 .. std.mem.indexOfAny(u8, rest, " \t") orelse rest.len];
    if (std.mem.eql(u8, word, "accept")) return true;
    if (std.mem.eql(u8, word, "reject")) return false;
    return error.BadVerdict;
}

fn parseExpect(rest: []const u8) HeaderError!Expect {
    if (std.mem.eql(u8, rest, "accept")) return .accept;
    if (std.mem.startsWith(u8, rest, "unsupported ")) {
        const construct = std.mem.trim(u8, rest["unsupported ".len..], " \t");
        if (construct.len == 0) return error.BadExpect;
        return .{ .unsupported = construct };
    }
    if (std.mem.startsWith(u8, rest, "reject ")) {
        var it = std.mem.tokenizeAny(u8, rest["reject ".len..], " \t");
        const pos = it.next() orelse return error.BadExpect;
        const colon = std.mem.indexOfScalar(u8, pos, ':') orelse return error.BadExpect;
        const line = std.fmt.parseInt(u32, pos[0..colon], 10) catch return error.BadExpect;
        const col = std.fmt.parseInt(u32, pos[colon + 1 ..], 10) catch return error.BadExpect;
        const message = std.mem.trim(u8, it.rest(), " \t");
        if (message.len == 0) return error.BadExpect;
        return .{ .reject = .{ .line = line, .col = col, .message = message } };
    }
    return error.BadExpect;
}

/// Reads the header of `text`. `expect` is required; `naga` and `tint` are optional; each key may appear once.
pub fn parseHeader(text: []const u8) HeaderError!Header {
    var expect: ?Expect = null;
    var naga: ?bool = null;
    var tint: ?bool = null;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (!std.mem.startsWith(u8, line, "//")) break;
        const body = std.mem.trimStart(u8, line[2..], " \t");
        if (std.mem.startsWith(u8, body, "expect:")) {
            if (expect != null) return error.DuplicateKey;
            expect = try parseExpect(std.mem.trim(u8, body["expect:".len..], " \t"));
        } else if (std.mem.startsWith(u8, body, "naga:")) {
            if (naga != null) return error.DuplicateKey;
            naga = try verdictWord(std.mem.trimStart(u8, body["naga:".len..], " \t"));
        } else if (std.mem.startsWith(u8, body, "tint:")) {
            if (tint != null) return error.DuplicateKey;
            tint = try verdictWord(std.mem.trimStart(u8, body["tint:".len..], " \t"));
        }
    }
    return .{ .expect = expect orelse return error.MissingExpect, .naga = naga, .tint = tint };
}

/// Compares the diagnostics of compiling `src` with `h.expect`. Null when they agree, else a one-line explanation allocated from `gpa`.
/// An accept needs no error; a reject needs an error whose line, byte column and first message line match; an `unsupported` needs the
/// unsupported diagnostic naming the construct.
pub fn mismatch(gpa: std.mem.Allocator, src: source.Source, h: Header, diagnostics: []const diag.Diagnostic) error{OutOfMemory}!?[]const u8 {
    const first: ?diag.Diagnostic = for (diagnostics) |d| {
        if (d.severity == .@"error") break d;
    } else null;
    switch (h.expect) {
        .accept => if (first) |d| return try got(gpa, src, "accept", d),
        .reject => |want| {
            const d = first orelse return try gpa.dupe(u8, "expected a rejection, got none");
            const lc = source.lineCol(src.text, d.span.start);
            const line_one = d.message[0 .. std.mem.indexOfScalar(u8, d.message, '\n') orelse d.message.len];
            if (lc.line != want.line or lc.col != want.col or !std.mem.eql(u8, line_one, want.message)) {
                return try std.fmt.allocPrint(gpa, "expected {d}:{d} {s}, got {d}:{d} {s}", .{ want.line, want.col, want.message, lc.line, lc.col, line_one });
            }
        },
        .unsupported => |construct| {
            const want = try diag.unsupportedMessage(gpa, construct);
            defer gpa.free(want);
            const d = first orelse return try gpa.dupe(u8, "expected an unsupported diagnostic, got none");
            if (!std.mem.eql(u8, d.message, want)) return try got(gpa, src, "unsupported", d);
        },
    }
    return null;
}

fn got(gpa: std.mem.Allocator, src: source.Source, want: []const u8, d: diag.Diagnostic) error{OutOfMemory}![]const u8 {
    const lc = source.lineCol(src.text, d.span.start);
    return std.fmt.allocPrint(gpa, "expected {s}, got {d}:{d} {s}", .{ want, lc.line, lc.col, d.message });
}

test "a header with every key" {
    const h = try parseHeader(
        \\// A free comment line.
        \\// expect: reject 2:7 cannot initialize 'let' of type 'f32' with value of type 'u32'
        \\//   naga:   accept  naga has no uniformity analysis
        \\// tint: reject
        \\fn f() {}
    );
    try std.testing.expectEqual(@as(u32, 2), h.expect.reject.line);
    try std.testing.expectEqual(@as(u32, 7), h.expect.reject.col);
    try std.testing.expectEqualStrings("cannot initialize 'let' of type 'f32' with value of type 'u32'", h.expect.reject.message);
    try std.testing.expectEqual(@as(?bool, true), h.naga);
    try std.testing.expectEqual(@as(?bool, false), h.tint);
}

test "accept and unsupported, with CRLF line ends" {
    try std.testing.expectEqual(Expect.accept, (try parseHeader("// expect: accept\r\nfn f() {}\r\n")).expect);
    const h = try parseHeader("//expect: unsupported non-ASCII identifier  \r\n");
    try std.testing.expectEqualStrings("non-ASCII identifier", h.expect.unsupported);
}

test "the header ends at the first line that is not a comment" {
    try std.testing.expectError(error.MissingExpect, parseHeader("fn f() {}\n// expect: accept\n"));
    try std.testing.expectError(error.MissingExpect, parseHeader(""));
    try std.testing.expectError(error.MissingExpect, parseHeader("// naga: accept\n"));
}

test "malformed headers" {
    try std.testing.expectError(error.DuplicateKey, parseHeader("// expect: accept\n// expect: accept\n"));
    try std.testing.expectError(error.DuplicateKey, parseHeader("// expect: accept\n// naga: accept\n// naga: reject\n"));
    try std.testing.expectError(error.DuplicateKey, parseHeader("// expect: accept\n// tint: accept\n// tint: reject\n"));
    try std.testing.expectError(error.BadExpect, parseHeader("// expect: maybe\n"));
    try std.testing.expectError(error.BadExpect, parseHeader("// expect: unsupported \n"));
    try std.testing.expectError(error.BadExpect, parseHeader("// expect: reject \n"));
    try std.testing.expectError(error.BadExpect, parseHeader("// expect: reject 3\n"));
    try std.testing.expectError(error.BadExpect, parseHeader("// expect: reject x:1 m\n"));
    try std.testing.expectError(error.BadExpect, parseHeader("// expect: reject 1:y m\n"));
    try std.testing.expectError(error.BadExpect, parseHeader("// expect: reject 1:2\n"));
    try std.testing.expectError(error.BadVerdict, parseHeader("// expect: accept\n// naga: fine\n"));
}

test "oracle verdicts follow expect unless overridden" {
    const rejecting = try parseHeader("// expect: reject 1:1 m\n// naga: accept\n");
    try std.testing.expect(!rejecting.oracleAccepts(.tint));
    try std.testing.expect(rejecting.oracleAccepts(.naga));
    const unsupported = try parseHeader("// expect: unsupported x\n// tint: reject\n");
    try std.testing.expect(unsupported.oracleAccepts(.naga));
    try std.testing.expect(!unsupported.oracleAccepts(.tint));
    try std.testing.expect((try parseHeader("// expect: accept\n")).oracleAccepts(.tint));
}

fn expectMismatch(text: []const u8, diagnostics: []const diag.Diagnostic, want: ?[]const u8) !void {
    const h = try parseHeader(text);
    const result = try mismatch(std.testing.allocator, .{ .path = "c.wgsl", .text = text }, h, diagnostics);
    defer if (result) |r| std.testing.allocator.free(r);
    if (want) |w| try std.testing.expectEqualStrings(w, result orelse return error.TestUnexpectedResult) else try std.testing.expectEqual(@as(?[]const u8, null), result);
}

test "mismatch: accept" {
    const text = "// expect: accept\nfn f() {}\n";
    try expectMismatch(text, &.{}, null);
    try expectMismatch(text, &.{.{ .severity = .warning, .span = .{ .start = 0, .len = 1 }, .message = "w" }}, null);
    try expectMismatch(text, &.{.{ .span = .{ .start = 18, .len = 1 }, .message = "boom" }}, "expected accept, got 2:1 boom");
}

test "mismatch: reject compares line, byte column and first message line" {
    const text = "// expect: reject 2:4 bad thing\nfn f() {}\n";
    const at: u32 = 32 + 3;
    try expectMismatch(text, &.{.{ .span = .{ .start = at, .len = 1 }, .message = "bad thing\nsecond line" }}, null);
    try expectMismatch(text, &.{}, "expected a rejection, got none");
    try expectMismatch(text, &.{.{ .span = .{ .start = at + 1, .len = 1 }, .message = "bad thing" }}, "expected 2:4 bad thing, got 2:5 bad thing");
    try expectMismatch(text, &.{.{ .span = .{ .start = at, .len = 1 }, .message = "other\nmore" }}, "expected 2:4 bad thing, got 2:4 other");
}

test "mismatch: unsupported needs the unsupported diagnostic naming the construct" {
    const text = "// expect: unsupported thing\nfn f() {}\n";
    try expectMismatch(text, &.{.{ .span = .{ .start = 29, .len = 1 }, .message = "'thing' is not supported by the wgz WGSL front end" }}, null);
    try expectMismatch(text, &.{}, "expected an unsupported diagnostic, got none");
    try expectMismatch(text, &.{.{ .span = .{ .start = 29, .len = 1 }, .message = "other" }}, "expected unsupported, got 2:1 other");
}
