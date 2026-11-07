//! `wgsl-check`: runs the WGSL front end over files and prints its diagnostics (`zig build wgsl-check -- file.wgsl...`).
//!
//! usage: wgsl_check <file.wgsl>...    prints `path: ok` for a clean file and the rendered diagnostics for the others;
//!        exit 1 when any file has an error, lowers to IR the verifier rejects, or cannot be read. It is the probe for any file, a consumer's shaders included.
const std = @import("std");
const wgsl = @import("wgsl");

/// Compiles `text` and writes either `path: ok` or its diagnostics to `w`. Returns whether the file is clean.
fn checkText(gpa: std.mem.Allocator, w: *std.Io.Writer, path: []const u8, text: []const u8) !bool {
    const src: wgsl.Source = .{ .path = path, .text = text };
    var result = try wgsl.compile(gpa, src);
    defer result.deinit();
    if (result.diagnostics.len == 0) {
        // An accepted file must also lower to IR that satisfies the verifier; anything else is a front-end bug.
        var scratch: std.heap.ArenaAllocator = .init(gpa);
        defer scratch.deinit();
        if (try wgsl.ir_verify.verify(scratch.allocator(), &result.module.?)) |violation| {
            try w.print("{s}: IR violation: {f}\n", .{ path, violation });
            return false;
        }
        try w.print("{s}: ok\n", .{path});
        return true;
    }
    try result.render(w, src);
    return false;
}

fn run(gpa: std.mem.Allocator, io: std.Io, w: *std.Io.Writer, files: []const [:0]const u8) !bool {
    if (files.len == 0) {
        try w.writeAll("usage: wgsl_check <file.wgsl>...\n");
        return false;
    }
    var all_clean = true;
    for (files) |path| {
        const text = std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .unlimited) catch |e| {
            try w.print("{s}: cannot read: {s}\n", .{ path, @errorName(e) });
            all_clean = false;
            continue;
        };
        defer gpa.free(text);
        if (!try checkText(gpa, w, path, text)) all_clean = false;
    }
    return all_clean;
}

/// Entry point.
pub fn main(init: std.process.Init) !void {
    const argv = try init.minimal.args.toSlice(init.arena.allocator());
    var out: std.Io.Writer.Allocating = .init(init.gpa);
    defer out.deinit();
    const ok = try run(init.gpa, init.io, &out.writer, argv[1..]);
    try std.Io.File.stdout().writeStreamingAll(init.io, out.written());
    if (!ok) std.process.exit(1);
}

test "a clean file prints ok, a faulty one its rendered diagnostic" {
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try std.testing.expect(try checkText(std.testing.allocator, &out.writer, "a.wgsl", "fn f() {}"));
    try std.testing.expect(!try checkText(std.testing.allocator, &out.writer, "b.wgsl", "fn f() { let x = 1 +; }"));
    try std.testing.expectEqualStrings(
        "a.wgsl: ok\nb.wgsl:1:21: error: unable to parse right side of + expression\nfn f() { let x = 1 +; }\n                    ^\n",
        out.written(),
    );
}

test "no files is a usage error and a missing file is reported" {
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try std.testing.expect(!try run(std.testing.allocator, std.testing.io, &out.writer, &.{}));
    try std.testing.expect(!try run(std.testing.allocator, std.testing.io, &out.writer, &.{"/nonexistent/x.wgsl"}));
    try std.testing.expect(std.mem.indexOf(u8, out.written(), "usage: wgsl_check") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.written(), "/nonexistent/x.wgsl: cannot read: FileNotFound") != null);
}
