//! Golden IR dumps: the text a lowered shader must dump to, and the extraction of wgz's own shaders from the Zig sources that
//! embed them. The test (`golden_tests.zig`) compares; only the `wgsl-golden` build step (`tools/wgsl_golden.zig`) writes.
//!
//! Goldens live beside what they describe: `cases/lower/<name>.ir` for the synthetic lowering cases, and
//! `golden/<name>.ir` for each entry of `sources`, one section per shader of the file.
const std = @import("std");
const ir_print = @import("ir_print.zig");
const wgsl = @import("wgsl.zig");

const Allocator = std.mem.Allocator;

/// How the shaders of a source file are found.
pub const Kind = enum {
    /// `\\` multiline strings in a Zig file (`blocks`).
    blocks,
    /// `.wgsl = "..."` one-line strings in a Zig file (`oneLineShaders`).
    one_line,
    /// The file is one shader.
    plain,
};

/// A file of the repository that holds shaders of wgz's own, relative to the repository root. Its golden is `golden/<name>.ir`.
pub const Source = struct { name: []const u8, path: []const u8, kind: Kind };

/// wgz's own shaders.
pub const sources = [_]Source{
    .{ .name = "acid", .path = "src/acid.zig", .kind = .blocks },
    .{ .name = "gpu_tests", .path = "src/gpu_tests.zig", .kind = .blocks },
    .{ .name = "fault_tests", .path = "src/fault_tests.zig", .kind = .blocks },
    .{ .name = "wasm_check", .path = "src/wasm_check.zig", .kind = .one_line },
    .{ .name = "demo", .path = "web/demo/demo.wgsl", .kind = .plain },
};

/// The shaders in `text`, a file of kind `kind`.
pub fn shadersOf(gpa: Allocator, kind: Kind, text: []const u8) ![]const []const u8 {
    return switch (kind) {
        .blocks => blocks(gpa, text),
        .one_line => oneLineShaders(gpa, text),
        .plain => gpa.dupe([]const u8, &.{text}),
    };
}

/// The dump of one shader, or its first diagnostic when it does not compile.
pub fn dump(gpa: Allocator, w: *std.Io.Writer, name: []const u8, text: []const u8) !void {
    var result = try wgsl.compile(gpa, .{ .path = name, .text = text });
    defer result.deinit();
    if (result.module) |*m| return ir_print.print(w, m);
    try result.render(w, .{ .path = name, .text = text });
}

/// The dump of every shader, each under a `=== shader N ===` line.
pub fn dumpAll(gpa: Allocator, shaders: []const []const u8) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(gpa);
    for (shaders, 0..) |text, i| {
        try out.writer.print("=== shader {d} ===\n", .{i});
        try dump(gpa, &out.writer, "shader", text);
    }
    return out.toOwnedSlice();
}

/// The WGSL blocks of a Zig source: each run of `\\` lines is one block. A block that follows a line ending in
/// `prelude ++` is also returned with the first block (the shared prelude) in front of it, as the code composes it.
/// Format arguments (`{s}`) become the name `x` and `{{`/`}}` their literal brace.
pub fn blocks(gpa: std.mem.Allocator, zig_source: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var cur: std.Io.Writer.Allocating = .init(gpa);
    var in_block = false;
    var after_prelude = false;
    var prelude: []const u8 = "";
    var lines = std.mem.splitScalar(u8, zig_source, '\n');
    while (true) {
        const line = lines.next();
        const trimmed = if (line) |l| std.mem.trimStart(u8, l, " \t") else "";
        if (line != null and std.mem.startsWith(u8, trimmed, "\\\\")) {
            if (in_block) try cur.writer.writeByte('\n');
            try cur.writer.writeAll(trimmed[2..]);
            in_block = true;
            continue;
        }
        if (in_block) {
            var text = cur.written();
            if (std.mem.indexOf(u8, text, "{s}") != null) {
                text = try std.mem.replaceOwned(u8, gpa, text, "{s}", "x");
                text = try std.mem.replaceOwned(u8, gpa, text, "{{", "{");
                text = try std.mem.replaceOwned(u8, gpa, text, "}}", "}");
            }
            text = try gpa.dupe(u8, text);
            if (after_prelude) {
                try out.append(gpa, try std.mem.concat(gpa, u8, &.{ prelude, "\n", text }));
            } else try out.append(gpa, text);
            if (out.items.len == 1 and std.mem.indexOf(u8, text, "@vertex fn vs(") != null) prelude = text;
            cur = .init(gpa);
            in_block = false;
        }
        if (line == null) break;
        after_prelude = std.mem.endsWith(u8, std.mem.trimEnd(u8, trimmed, " \t\r"), "prelude ++");
    }
    return out.items;
}

pub fn oneLineShaders(gpa: std.mem.Allocator, zig_source: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    const key = ".wgsl = \"";
    var rest = zig_source;
    while (std.mem.indexOf(u8, rest, key)) |at| {
        rest = rest[at + key.len ..];
        const end = std.mem.indexOfScalar(u8, rest, '"').?;
        try out.append(gpa, rest[0..end]);
    }
    return out.items;
}

