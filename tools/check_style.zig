//! Fails on style drift: tracked JS indented with spaces instead of tabs (spaces are allowed only for alignment
//! after a tab-indented prefix), and tracked Zig files that are not `zig fmt` clean.
//! Run as `zig build check-style` (which passes the build's own zig); standalone: `zig run tools/check_style.zig -- [zig-exe]`
//! from inside the repo. Without an argument zig comes from $ZIG, else PATH. Exit 1 on any violation.
const std = @import("std");

/// Tracked files the JS indentation rule skips (generated).
const skip = [_][]const u8{"web/wgz_enums.js"};

/// Writes one `path:line: ...` message per line of `content` indented with spaces, returning how many it wrote.
pub fn checkJsIndent(w: *std.Io.Writer, path: []const u8, content: []const u8) !usize {
    var bad: usize = 0;
    var no: usize = 1;
    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |ln| : (no += 1) {
        if (std.mem.startsWith(u8, ln, "  ")) {
            try w.print("{s}:{d}: indent with tabs, not spaces\n", .{ path, no });
            bad += 1;
        }
    }
    return bad;
}

/// Reports the result of `zig fmt --check` (`stdout` lists the files needing a format) and returns the violation count.
/// A failing run that names no file is reported verbatim from `stderr` and counts as one.
pub fn reportFmt(w: *std.Io.Writer, stdout: []const u8, stderr: []const u8, failed: bool) !usize {
    var bad: usize = 0;
    var lines = std.mem.splitScalar(u8, stdout, '\n');
    while (lines.next()) |f| {
        if (f.len == 0) continue;
        try w.print("{s}: not zig fmt clean (run zig fmt {s})\n", .{ f, f });
        bad += 1;
    }
    if (failed and bad == 0) {
        try w.print("{s}\n", .{std.mem.trim(u8, stderr, &std.ascii.whitespace)});
        return 1;
    }
    return bad;
}

fn isSkipped(path: []const u8) bool {
    for (skip) |s| if (std.mem.eql(u8, s, path)) return true;
    return false;
}

fn runOut(gpa: std.mem.Allocator, io: std.Io, root: []const u8, args: []const []const u8) ![]u8 {
    const r = try std.process.run(gpa, io, .{ .argv = args, .cwd = .{ .path = root } });
    gpa.free(r.stderr);
    if (!r.term.success()) {
        gpa.free(r.stdout);
        return error.GitFailed;
    }
    return r.stdout;
}

/// Entry point; see the file doc for usage.
pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    const argv = try init.minimal.args.toSlice(init.arena.allocator());
    const zig: []const u8 = if (argv.len > 1) argv[1] else init.environ_map.get("ZIG") orelse "zig";

    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    const w = &out.writer;

    const top = try runOut(gpa, io, ".", &.{ "git", "rev-parse", "--show-toplevel" });
    defer gpa.free(top);
    const root = std.mem.trim(u8, top, &std.ascii.whitespace);

    var bad: usize = 0;
    const js = try runOut(gpa, io, root, &.{ "git", "ls-files", "*.js", "*.mjs" });
    defer gpa.free(js);
    var js_it = std.mem.splitScalar(u8, js, '\n');
    while (js_it.next()) |f| {
        if (f.len == 0 or isSkipped(f)) continue;
        const content = try std.Io.Dir.cwd().readFileAlloc(io, try std.Io.Dir.path.join(init.arena.allocator(), &.{ root, f }), gpa, .unlimited);
        defer gpa.free(content);
        bad += try checkJsIndent(w, f, content);
    }

    const zigs = try runOut(gpa, io, root, &.{ "git", "ls-files", "*.zig" });
    defer gpa.free(zigs);
    var argv_fmt: std.ArrayList([]const u8) = .empty;
    defer argv_fmt.deinit(gpa);
    try argv_fmt.appendSlice(gpa, &.{ zig, "fmt", "--check" });
    var zig_it = std.mem.splitScalar(u8, zigs, '\n');
    while (zig_it.next()) |f| if (f.len != 0) try argv_fmt.append(gpa, f);
    if (argv_fmt.items.len > 3) {
        if (std.process.run(gpa, io, .{ .argv = argv_fmt.items, .cwd = .{ .path = root } })) |r| {
            defer gpa.free(r.stdout);
            defer gpa.free(r.stderr);
            bad += try reportFmt(w, r.stdout, r.stderr, !r.term.success());
        } else |_| {
            try w.writeAll("zig not found ($ZIG or PATH): cannot check Zig formatting\n");
            bad += 1;
        }
    }

    if (bad != 0) try w.print("{d} style violation(s)\n", .{bad});
    try std.Io.File.stdout().writeStreamingAll(io, out.written());
    if (bad != 0) std.process.exit(1);
}

test "spaces at the start of a JS line are flagged, tabs and mid-line alignment are not" {
    var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();
    const n = try checkJsIndent(&aw.writer, "a.js", "ok\n\tx = 1;\n\t\tfoo,  bar\n  bad\n\t  aligned\n   worse\n");
    try std.testing.expectEqual(@as(usize, 2), n);
    try std.testing.expectEqualStrings("a.js:4: indent with tabs, not spaces\na.js:6: indent with tabs, not spaces\n", aw.written());
}

test "a clean JS file reports nothing" {
    var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();
    try std.testing.expectEqual(@as(usize, 0), try checkJsIndent(&aw.writer, "a.js", ""));
    try std.testing.expectEqualStrings("", aw.written());
}

test "each file zig fmt names is reported" {
    var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();
    try std.testing.expectEqual(@as(usize, 2), try reportFmt(&aw.writer, "src/a.zig\nsrc/b.zig\n", "", true));
    try std.testing.expectEqualStrings("src/a.zig: not zig fmt clean (run zig fmt src/a.zig)\nsrc/b.zig: not zig fmt clean (run zig fmt src/b.zig)\n", aw.written());
}

test "a failing zig fmt that names no file reports its stderr as one violation" {
    var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();
    try std.testing.expectEqual(@as(usize, 1), try reportFmt(&aw.writer, "", "error: boom\n", true));
    try std.testing.expectEqualStrings("error: boom\n", aw.written());
}

test "a passing zig fmt reports nothing" {
    var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();
    try std.testing.expectEqual(@as(usize, 0), try reportFmt(&aw.writer, "", "", false));
}
