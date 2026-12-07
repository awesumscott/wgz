//! Fails on style drift: tracked JS indented with spaces instead of tabs (spaces are allowed only for alignment
//! after a tab-indented prefix), tracked Zig files that are not `zig fmt` clean, and a Zig file outside the port's backend
//! directories that imports a backend's bindings (`docs/design/d3d12-backend.md`, "Core and backends").
//! Run as `zig build check-style` (which passes the build's own zig); standalone: `zig run tools/check_style.zig -- [zig-exe]`
//! from inside the repo. Without an argument zig comes from $ZIG, else PATH. Exit 1 on any violation.
const std = @import("std");

/// Tracked files the JS indentation rule skips (generated).
const skip = [_][]const u8{"web/wgz_enums.js"};

/// The directories whose files may import a backend's bindings.
const backend_dirs = [_][]const u8{ "src/port/vulkan/", "src/port/d3d12/" };

/// The backends' bindings, by file name.
const backend_bindings = [_][]const u8{ "vk.zig", "d3d12.zig" };

/// Files outside the backend directories that still import a backend's bindings because the port split has not reached them yet.
/// Each split slice moves the backend halves of its files out and takes them off; an entry that no longer imports one is reported.
const not_yet_split = [_][]const u8{
    "src/port/adapter.zig",       "src/port/alloc.zig",              "src/port/bind_group.zig",      "src/port/buffer.zig",
    "src/port/buffer_tests.zig",  "src/port/compute_tests.zig",      "src/port/copy_tests.zig",      "src/port/depth_tests.zig",
    "src/port/device.zig",        "src/port/driver_fault_tests.zig", "src/port/driver_tests.zig",    "src/port/ext.zig",
    "src/port/fake_vk.zig",       "src/port/format.zig",             "src/port/instance.zig",        "src/port/layout.zig",
    "src/port/pass_tests.zig",    "src/port/pipeline.zig",           "src/port/port.zig",            "src/port/query.zig",
    "src/port/query_tests.zig",   "src/port/queue.zig",              "src/port/render_pipeline.zig", "src/port/render_tests.zig",
    "src/port/review_tests.zig",  "src/port/sampler.zig",            "src/port/sampling_tests.zig",  "src/port/shader.zig",
    "src/port/surface.zig",       "src/port/surface_tests.zig",      "src/port/texture.zig",         "src/port/texture_fault_tests.zig",
    "src/port/texture_tests.zig", "src/port/translate.zig",
};

/// A tracked file and its contents.
pub const Source = struct { path: []const u8, content: []const u8 };

/// Whether `content` has an `@import` of a backend's bindings: a path whose file name is one of `backend_bindings`.
pub fn importsBackend(content: []const u8) bool {
    const open = "@import(\"";
    var rest = content;
    while (std.mem.indexOf(u8, rest, open)) |at| {
        rest = rest[at + open.len ..];
        const end = std.mem.indexOfScalar(u8, rest, '"') orelse return false;
        const name = std.fs.path.basenamePosix(rest[0..end]);
        for (backend_bindings) |b| if (std.mem.eql(u8, name, b)) return true;
        rest = rest[end..];
    }
    return false;
}

fn listed(list: []const []const u8, path: []const u8) bool {
    for (list) |s| if (std.mem.eql(u8, s, path)) return true;
    return false;
}

/// Writes one message per file of `sources` outside `backend_dirs` that imports a backend's bindings and is not in `allowed`, and
/// one per entry of `allowed` that names no such importer (split already, or gone), returning how many it wrote.
pub fn checkBackendImports(w: *std.Io.Writer, sources: []const Source, allowed: []const []const u8) !usize {
    var bad: usize = 0;
    for (sources) |s| {
        const inside = for (backend_dirs) |d| {
            if (std.mem.startsWith(u8, s.path, d)) break true;
        } else false;
        if (inside or !importsBackend(s.content) or listed(allowed, s.path)) continue;
        try w.print("{s}: imports a backend's bindings outside src/port/vulkan/ and src/port/d3d12/\n", .{s.path});
        bad += 1;
    }
    for (allowed) |a| {
        const still = for (sources) |s| {
            if (std.mem.eql(u8, s.path, a)) break importsBackend(s.content);
        } else false;
        if (still) continue;
        try w.print("{s}: no longer imports a backend's bindings; take it off not_yet_split in tools/check_style.zig\n", .{a});
        bad += 1;
    }
    return bad;
}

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
    var sources: std.ArrayList(Source) = .empty;
    var zig_it = std.mem.splitScalar(u8, zigs, '\n');
    while (zig_it.next()) |f| if (f.len != 0) {
        try argv_fmt.append(gpa, f);
        const arena = init.arena.allocator();
        const content = try std.Io.Dir.cwd().readFileAlloc(io, try std.Io.Dir.path.join(arena, &.{ root, f }), arena, .unlimited);
        try sources.append(arena, .{ .path = f, .content = content });
    };
    bad += try checkBackendImports(w, sources.items, &not_yet_split);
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

test "an import of a backend's bindings is found by file name, in any directory" {
    try std.testing.expect(importsBackend("const vk = @import(\"vk.zig\");"));
    try std.testing.expect(importsBackend("const a = @import(\"std\");\nconst d = @import(\"../d3d12.zig\");"));
    try std.testing.expect(!importsBackend("const fake = @import(\"fake_vk.zig\");\nconst s = @import(\"vulkan/sync.zig\");"));
    try std.testing.expect(!importsBackend("const x = \"vk.zig\";"));
    try std.testing.expect(!importsBackend("const broken = @import(\"vk.zig"));
}

test "a file outside the backend directories that imports the bindings is reported unless it is not split yet" {
    var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();
    const sources = [_]Source{
        .{ .path = "src/port/state.zig", .content = "const vk = @import(\"vk.zig\");" },
        .{ .path = "src/port/vulkan/sync.zig", .content = "const vk = @import(\"../vk.zig\");" },
        .{ .path = "src/port/d3d12/sync.zig", .content = "const d = @import(\"../d3d12.zig\");" },
        .{ .path = "src/port/texture.zig", .content = "const vk = @import(\"vk.zig\");" },
        .{ .path = "src/port/encoder.zig", .content = "const std = @import(\"std\");" },
    };
    try std.testing.expectEqual(@as(usize, 1), try checkBackendImports(&aw.writer, &sources, &.{"src/port/texture.zig"}));
    try std.testing.expectEqualStrings("src/port/state.zig: imports a backend's bindings outside src/port/vulkan/ and src/port/d3d12/\n", aw.written());
}

test "a not-yet-split entry that imports no bindings, or names no file, is reported" {
    var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();
    const sources = [_]Source{.{ .path = "src/port/encoder.zig", .content = "const std = @import(\"std\");" }};
    try std.testing.expectEqual(@as(usize, 2), try checkBackendImports(&aw.writer, &sources, &.{ "src/port/encoder.zig", "src/port/gone.zig" }));
    try std.testing.expectEqualStrings(
        "src/port/encoder.zig: no longer imports a backend's bindings; take it off not_yet_split in tools/check_style.zig\n" ++
            "src/port/gone.zig: no longer imports a backend's bindings; take it off not_yet_split in tools/check_style.zig\n",
        aw.written(),
    );
}

test "the not-yet-split list is outside the backend directories and names each file once" {
    for (not_yet_split, 0..) |a, i| {
        for (backend_dirs) |d| try std.testing.expect(!std.mem.startsWith(u8, a, d));
        try std.testing.expect(!listed(not_yet_split[i + 1 ..], a));
    }
}
