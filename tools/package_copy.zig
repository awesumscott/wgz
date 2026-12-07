//! `package_copy`: lays out packages as a fetch would, each holding only the `.paths` its `build.zig.zon` lists, so a build against
//! the copy fails when a file the package needs is missing from `.paths` (docs/design/zig-webgpu-port.md, "Becoming the default").
//!
//! usage: package_copy <dir> [--keep <sub path>]... (<package dir> <sub path>)...
//!
//! `<dir>/pkg` is rebuilt from scratch: each package's `.paths` are copied to `<dir>/pkg/<sub path>`. A `--keep` path under
//! `<dir>/pkg` (a dependency fetch directory, say) survives the rebuild.
const std = @import("std");

const Dir = std.Io.Dir;

/// One package to copy: its directory and where it goes under the copy's root.
const Package = struct { src: []const u8, sub: []const u8 };

/// What the command line asks for.
const Args = struct {
    dir: []const u8,
    keep: []const []const u8,
    packages: []const Package,
};

/// The arguments after the program name; null unless they are the directory, then `--keep <path>` pairs, then at least one
/// `<package dir> <sub path>` pair.
fn parseArgs(arena: std.mem.Allocator, argv: []const []const u8) !?Args {
    if (argv.len == 0) return null;
    var keep: std.ArrayList([]const u8) = .empty;
    var i: usize = 1;
    while (i < argv.len and std.mem.eql(u8, argv[i], "--keep")) : (i += 2) {
        if (i + 1 >= argv.len) return null;
        try keep.append(arena, argv[i + 1]);
    }
    const rest = argv[i..];
    if (rest.len == 0 or rest.len % 2 != 0) return null;
    const packages = try arena.alloc(Package, rest.len / 2);
    for (packages, 0..) |*p, n| p.* = .{ .src = rest[2 * n], .sub = rest[2 * n + 1] };
    return .{ .dir = argv[0], .keep = keep.items, .packages = packages };
}

/// The `.paths` of the package manifest `zon`, allocated in `arena`; other fields are ignored. On `error.ParseZon`, `diag` says why.
fn manifestPaths(gpa: std.mem.Allocator, arena: std.mem.Allocator, zon: [:0]const u8, diag: *std.zon.parse.Diagnostics) ![]const []const u8 {
    const m = try std.zon.parse.fromSlice(struct { paths: []const []const u8 }, .{
        .gpa = gpa,
        .arena = arena,
        .source = zon,
        .diagnostics = diag,
        .ignore_unknown_fields = true,
    });
    return m.paths;
}

/// Copies the file or directory tree `path` of `src` to the same path under `dest`.
fn copyPath(gpa: std.mem.Allocator, io: std.Io, src: Dir, dest: Dir, path: []const u8) !void {
    const stat = try src.statFile(io, path, .{});
    if (stat.kind != .directory) {
        if (std.fs.path.dirname(path)) |parent| try dest.createDirPath(io, parent);
        return src.copyFile(path, dest, path, io, .{});
    }
    try dest.createDirPath(io, path);
    var from = try src.openDir(io, path, .{ .iterate = true });
    defer from.close(io);
    var to = try dest.openDir(io, path, .{});
    defer to.close(io);
    var walker = try from.walk(gpa);
    defer walker.deinit();
    while (try walker.next(io)) |e| switch (e.kind) {
        .directory => try to.createDirPath(io, e.path),
        else => try from.copyFile(e.path, to, e.path, io, .{}),
    };
}

/// Copies the `.paths` that `src/build.zig.zon` lists from `src` to `dest`.
fn copyPackage(gpa: std.mem.Allocator, io: std.Io, src: Dir, dest: Dir) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const zon = try src.readFileAllocOptions(io, "build.zig.zon", arena.allocator(), .unlimited, .of(u8), 0);
    var diag: std.zon.parse.Diagnostics = undefined;
    const paths = manifestPaths(gpa, arena.allocator(), zon, &diag) catch |err| {
        if (err == error.ParseZon) diag.log("build.zig.zon");
        return err;
    };
    for (paths) |p| try copyPath(gpa, io, src, dest, p);
}

/// Rebuilds `dir/pkg` from `packages`, keeping the `keep` paths under it (moved aside to `dir/keep/<n>` meanwhile).
fn refresh(gpa: std.mem.Allocator, io: std.Io, dir: Dir, keep: []const []const u8, packages: []const Package) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    try dir.deleteTree(io, "keep");
    try dir.createDirPath(io, "keep");
    var kept: std.ArrayList(bool) = .empty;
    for (keep, 0..) |k, n| {
        const from = try std.fs.path.join(a, &.{ "pkg", k });
        const moved = if (dir.rename(from, dir, try std.fmt.allocPrint(a, "keep/{d}", .{n}), io)) true else |err| switch (err) {
            error.FileNotFound => false,
            else => return err,
        };
        try kept.append(a, moved);
    }
    try dir.deleteTree(io, "pkg");
    try dir.createDirPath(io, "pkg");
    var root = try dir.openDir(io, "pkg", .{});
    defer root.close(io);
    for (packages) |p| {
        var src = try Dir.cwd().openDir(io, p.src, .{});
        defer src.close(io);
        try root.createDirPath(io, p.sub);
        var dest = try root.openDir(io, p.sub, .{});
        defer dest.close(io);
        try copyPackage(gpa, io, src, dest);
    }
    for (keep, kept.items, 0..) |k, moved, n| {
        if (!moved) continue;
        if (std.fs.path.dirname(k)) |parent| try root.createDirPath(io, parent);
        try dir.rename(try std.fmt.allocPrint(a, "keep/{d}", .{n}), root, k, io);
    }
    try dir.deleteTree(io, "keep");
}

/// Entry point.
pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const argv = try init.minimal.args.toSlice(arena);
    const args = try parseArgs(arena, @ptrCast(argv[1..])) orelse {
        std.debug.print("usage: package_copy <dir> [--keep <sub path>]... (<package dir> <sub path>)...\n", .{});
        std.process.exit(2);
    };
    try Dir.cwd().createDirPath(init.io, args.dir);
    var dir = try Dir.cwd().openDir(init.io, args.dir, .{});
    defer dir.close(init.io);
    try refresh(init.gpa, init.io, dir, args.keep, args.packages);
}

test "the arguments are the directory, --keep pairs and package pairs" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const args = (try parseArgs(a, &.{ "d", "--keep", "k1", "--keep", "k2", "p", ".", "q", "sub/q" })).?;
    try std.testing.expectEqualStrings("d", args.dir);
    try std.testing.expectEqual(2, args.keep.len);
    try std.testing.expectEqualStrings("k2", args.keep[1]);
    try std.testing.expectEqual(2, args.packages.len);
    try std.testing.expectEqualStrings("q", args.packages[1].src);
    try std.testing.expectEqualStrings("sub/q", args.packages[1].sub);
    try std.testing.expect(try parseArgs(a, &.{}) == null);
    try std.testing.expect(try parseArgs(a, &.{"d"}) == null);
    try std.testing.expect(try parseArgs(a, &.{ "d", "p" }) == null);
    try std.testing.expect(try parseArgs(a, &.{ "d", "--keep" }) == null);
}

test "the manifest's paths are read and its other fields ignored" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var diag: std.zon.parse.Diagnostics = undefined;
    const paths = try manifestPaths(std.testing.allocator, arena.allocator(),
        \\.{ .name = .x, .version = "0.0.0", .dependencies = .{ .d = .{ .path = "d" } }, .fingerprint = 0x1, .paths = .{ "build.zig", "src" } }
    , &diag);
    try std.testing.expectEqual(2, paths.len);
    try std.testing.expectEqualStrings("src", paths[1]);
    try std.testing.expectError(error.ParseZon, manifestPaths(std.testing.allocator, arena.allocator(), ".{ .name = .x }", &diag));
}

fn expectFile(dir: Dir, path: []const u8, want: []const u8) !void {
    const got = try dir.readFileAlloc(std.testing.io, path, std.testing.allocator, .unlimited);
    defer std.testing.allocator.free(got);
    try std.testing.expectEqualStrings(want, got);
}

fn expectMissing(dir: Dir, path: []const u8) !void {
    try std.testing.expectError(error.FileNotFound, dir.statFile(std.testing.io, path, .{}));
}

test "only the listed paths are copied, the kept ones survive and stale files go" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const t = tmp.dir;
    // A package with a listed file, a listed nested file, a listed tree and an unlisted file, and a second package placed below it.
    try t.createDirPath(io, "a/src/deep");
    try t.writeFile(io, .{ .sub_path = "a/build.zig.zon", .data = ".{ .name = .a, .paths = .{ \"build.zig.zon\", \"src\", \"tools/one.zig\" } }" });
    try t.writeFile(io, .{ .sub_path = "a/src/deep/x.zig", .data = "x" });
    try t.createDirPath(io, "a/tools");
    try t.writeFile(io, .{ .sub_path = "a/tools/one.zig", .data = "one" });
    try t.writeFile(io, .{ .sub_path = "a/tools/other.zig", .data = "other" });
    try t.createDirPath(io, "b");
    try t.writeFile(io, .{ .sub_path = "b/build.zig.zon", .data = ".{ .paths = .{\"build.zig.zon\"} }" });

    var out = try t.createDirPathOpen(io, "out", .{});
    defer out.close(io);
    // `refresh` opens package directories from the cwd, so give it absolute ones.
    const root = try t.realPathFileAlloc(io, ".", std.testing.allocator);
    defer std.testing.allocator.free(root);
    const abs_a = try std.fs.path.join(std.testing.allocator, &.{ root, "a" });
    defer std.testing.allocator.free(abs_a);
    const abs_b = try std.fs.path.join(std.testing.allocator, &.{ root, "b" });
    defer std.testing.allocator.free(abs_b);
    const abs: []const Package = &.{ .{ .src = abs_a, .sub = "." }, .{ .src = abs_b, .sub = "tests/b" } };
    try refresh(std.testing.allocator, io, out, &.{ "tests/b/zig-pkg", "absent" }, abs);
    try expectFile(out, "pkg/src/deep/x.zig", "x");
    try expectFile(out, "pkg/tools/one.zig", "one");
    try expectMissing(out, "pkg/tools/other.zig");
    try expectFile(out, "pkg/tests/b/build.zig.zon", ".{ .paths = .{\"build.zig.zon\"} }");

    // A fetch directory written into the copy, and a file the package no longer lists.
    try out.createDirPath(io, "pkg/tests/b/zig-pkg");
    try out.writeFile(io, .{ .sub_path = "pkg/tests/b/zig-pkg/f", .data = "fetched" });
    try out.writeFile(io, .{ .sub_path = "pkg/stale.zig", .data = "stale" });
    try refresh(std.testing.allocator, io, out, &.{ "tests/b/zig-pkg", "absent" }, abs);
    try expectFile(out, "pkg/tests/b/zig-pkg/f", "fetched");
    try expectMissing(out, "pkg/stale.zig");
    try expectMissing(out, "keep");
}
