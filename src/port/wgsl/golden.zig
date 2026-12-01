//! Golden IR dumps: the text a lowered shader must dump to. wgz's own shader set arrives as composed texts from the shader build
//! step (`wgz_shader_texts`, see `src/shaders.zig`); the two shaders outside it are read from their files. The test
//! (`golden_tests.zig`) compares; only the `wgsl-golden` build step (`tools/wgsl_golden.zig`) writes.
//!
//! Goldens live beside what they describe: `cases/lower/<name>.ir` for the synthetic lowering cases, `golden/shaders.ir` for the
//! shader set (one section per shader, named) and `golden/<name>.ir` for each entry of `sources`.
const std = @import("std");
const ir_print = @import("ir_print.zig");
const wgsl = @import("wgsl.zig");

const Allocator = std.mem.Allocator;

/// How the shaders of a source file are found.
pub const Kind = enum {
    /// `.wgsl = "..."` one-line strings in a Zig file (`oneLineShaders`).
    one_line,
    /// The file is one shader.
    plain,
};

/// A file of the repository that holds shaders of wgz's own, relative to the repository root. Its golden is `golden/<name>.ir`.
pub const Source = struct { name: []const u8, path: []const u8, kind: Kind };

/// wgz's own shaders that are not in its shader set: the wasm-only ones.
pub const sources = [_]Source{
    .{ .name = "wasm_check", .path = "src/wasm_check.zig", .kind = .one_line },
    .{ .name = "demo", .path = "web/demo/demo.wgsl", .kind = .plain },
};

/// The shaders in `text`, a file of kind `kind`.
pub fn shadersOf(gpa: Allocator, kind: Kind, text: []const u8) ![]const []const u8 {
    return switch (kind) {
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

/// A shader of the shader set: its name and composed text.
pub const Named = struct { name: []const u8, text: []const u8 };

/// The dump of every shader of the set, each under a `=== shader <name> ===` line.
pub fn dumpNamed(gpa: Allocator, shaders: []const Named) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(gpa);
    for (shaders) |s| {
        try out.writer.print("=== shader {s} ===\n", .{s.name});
        try dump(gpa, &out.writer, s.name, s.text);
    }
    return out.toOwnedSlice();
}

/// The string of each `.wgsl = "..."` in a Zig source.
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
