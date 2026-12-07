//! `package_copy`: lays out packages as a fetch would, each holding only the `.paths` its `build.zig.zon` lists, so a build against
//! the copy fails when a file the package needs is missing from `.paths` (docs/design/zig-webgpu-port.md, "Becoming the default").
//!
//! usage: package_copy <dir> [--tracked <list>] (<package dir> <sub path>)...
//!        package_copy --absent <dir> <name>...
//!
//! `<dir>/pkg` is rebuilt from scratch: each package's `.paths` are copied to `<dir>/pkg/<sub path>`. With `--tracked`, a file is
//! copied only when `<list>` (the output of `git ls-files -z` at the copy's root) names it as `<sub path>/<path>`, so a file a
//! commit would leave out (untracked, or ignored like a fetch directory) is left out of the copy too.
//!
//! `--absent` exits 1, naming them, when any of the entries `<name>` exist in `<dir>` (a package that must not have been fetched).
const std = @import("std");

const Dir = std.Io.Dir;

/// One package to copy: its directory and where it goes under the copy's root.
const Package = struct { src: []const u8, sub: []const u8 };

/// What the command line asks for.
const Args = union(enum) {
    copy: struct {
        dir: []const u8,
        tracked: ?[]const u8,
        packages: []const Package,
    },
    absent: struct {
        dir: []const u8,
        names: []const []const u8,
    },
};

/// The arguments after the program name; null unless they are `--absent`, the directory and at least one name, or the directory,
/// then an optional `--tracked <list>`, then at least one `<package dir> <sub path>` pair.
fn parseArgs(arena: std.mem.Allocator, argv: []const []const u8) !?Args {
    if (argv.len == 0) return null;
    if (std.mem.eql(u8, argv[0], "--absent")) {
        if (argv.len < 3) return null;
        return .{ .absent = .{ .dir = argv[1], .names = argv[2..] } };
    }
    var tracked: ?[]const u8 = null;
    var i: usize = 1;
    if (i < argv.len and std.mem.eql(u8, argv[i], "--tracked")) {
        if (i + 1 >= argv.len) return null;
        tracked = argv[i + 1];
        i += 2;
    }
    const rest = argv[i..];
    if (rest.len == 0 or rest.len % 2 != 0) return null;
    const packages = try arena.alloc(Package, rest.len / 2);
    for (packages, 0..) |*p, n| p.* = .{ .src = rest[2 * n], .sub = rest[2 * n + 1] };
    return .{ .copy = .{ .dir = argv[0], .tracked = tracked, .packages = packages } };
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

/// The files a copy may hold, as paths from the copy's root with `/` separators: the entries of a NUL-separated list (`git ls-files
/// -z`), whose slices it keeps. Null means every file.
const Tracked = struct {
    set: std.StringHashMapUnmanaged(void) = .empty,

    /// The entries of `list`, which must outlive the result.
    fn parse(gpa: std.mem.Allocator, list: []const u8) !Tracked {
        var t: Tracked = .{};
        errdefer t.set.deinit(gpa);
        var it = std.mem.splitScalar(u8, list, 0);
        while (it.next()) |p| if (p.len != 0) try t.set.put(gpa, p, {});
        return t;
    }

    fn deinit(t: *Tracked, gpa: std.mem.Allocator) void {
        t.set.deinit(gpa);
    }

    /// Whether the file `path` of the package copied to `sub` is listed.
    fn has(t: Tracked, gpa: std.mem.Allocator, sub: []const u8, path: []const u8) !bool {
        const key = if (std.mem.eql(u8, sub, ".")) try gpa.dupe(u8, path) else try std.mem.concat(gpa, u8, &.{ sub, "/", path });
        defer gpa.free(key);
        std.mem.replaceScalar(u8, key, '\\', '/');
        return t.set.contains(key);
    }
};

/// Where a package goes: `dest`, at `sub` under the copy's root, holding the files `tracked` lists (all when null).
const Dest = struct { dir: Dir, sub: []const u8, tracked: ?Tracked };

/// Copies the file `path` of `src` to the same path under `dest`, unless `dest.tracked` leaves it out.
fn copyFile(gpa: std.mem.Allocator, io: std.Io, src: Dir, dest: Dest, from_root: []const u8, path: []const u8) !void {
    if (dest.tracked) |t| if (!try t.has(gpa, dest.sub, from_root)) return;
    if (std.fs.path.dirname(path)) |parent| try dest.dir.createDirPath(io, parent);
    try src.copyFile(path, dest.dir, path, io, .{});
}

/// Copies the file or directory tree `path` of `src` to the same path under `dest`.
fn copyPath(gpa: std.mem.Allocator, io: std.Io, src: Dir, dest: Dest, path: []const u8) !void {
    const stat = try src.statFile(io, path, .{});
    if (stat.kind != .directory) return copyFile(gpa, io, src, dest, path, path);
    var from = try src.openDir(io, path, .{ .iterate = true });
    defer from.close(io);
    try dest.dir.createDirPath(io, path);
    var to = try dest.dir.openDir(io, path, .{});
    defer to.close(io);
    var walker = try from.walk(gpa);
    defer walker.deinit();
    while (try walker.next(io)) |e| {
        if (e.kind == .directory) continue; // made with the files in them
        const from_root = try std.fs.path.join(gpa, &.{ path, e.path });
        defer gpa.free(from_root);
        try copyFile(gpa, io, from, .{ .dir = to, .sub = dest.sub, .tracked = dest.tracked }, from_root, e.path);
    }
}

/// Copies the `.paths` that `src/build.zig.zon` lists from `src` to `dest`.
fn copyPackage(gpa: std.mem.Allocator, io: std.Io, src: Dir, dest: Dest) !void {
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

/// Rebuilds `dir/pkg` from `packages`, with only the files `tracked` lists when it is not null.
fn refresh(gpa: std.mem.Allocator, io: std.Io, dir: Dir, tracked: ?Tracked, packages: []const Package) !void {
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
        try copyPackage(gpa, io, src, .{ .dir = dest, .sub = p.sub, .tracked = tracked });
    }
}

/// The entries of `names` that exist in `dir`, allocated in `arena`.
fn present(arena: std.mem.Allocator, io: std.Io, dir: Dir, names: []const []const u8) ![]const []const u8 {
    var found: std.ArrayList([]const u8) = .empty;
    for (names) |n| {
        _ = dir.statFile(io, n, .{}) catch |err| switch (err) {
            error.FileNotFound => continue,
            else => return err,
        };
        try found.append(arena, n);
    }
    return found.items;
}

/// Entry point.
pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    const argv = try init.minimal.args.toSlice(arena);
    const args = try parseArgs(arena, @ptrCast(argv[1..])) orelse {
        std.debug.print("usage: package_copy <dir> [--tracked <list>] (<package dir> <sub path>)...\n       package_copy --absent <dir> <name>...\n", .{});
        std.process.exit(2);
    };
    switch (args) {
        .copy => |c| {
            var tracked: ?Tracked = if (c.tracked) |path|
                try .parse(init.gpa, try Dir.cwd().readFileAlloc(io, path, arena, .unlimited))
            else
                null;
            defer if (tracked) |*t| t.deinit(init.gpa);
            try Dir.cwd().createDirPath(io, c.dir);
            var dir = try Dir.cwd().openDir(io, c.dir, .{});
            defer dir.close(io);
            try refresh(init.gpa, io, dir, tracked, c.packages);
        },
        .absent => |a| {
            var dir = try Dir.cwd().openDir(io, a.dir, .{});
            defer dir.close(io);
            const found = try present(arena, io, dir, a.names);
            for (found) |n| std.debug.print("package_copy: {s}/{s} exists, and must not\n", .{ a.dir, n });
            if (found.len != 0) std.process.exit(1);
        },
    }
}

test "the arguments are the directory, an optional tracked list and package pairs, or --absent" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const args = (try parseArgs(a, &.{ "d", "--tracked", "list", "p", ".", "q", "sub/q" })).?.copy;
    try std.testing.expectEqualStrings("d", args.dir);
    try std.testing.expectEqualStrings("list", args.tracked.?);
    try std.testing.expectEqual(2, args.packages.len);
    try std.testing.expectEqualStrings("q", args.packages[1].src);
    try std.testing.expectEqualStrings("sub/q", args.packages[1].sub);
    try std.testing.expect((try parseArgs(a, &.{ "d", "p", "." })).?.copy.tracked == null);
    const absent = (try parseArgs(a, &.{ "--absent", "d", "x", "y" })).?.absent;
    try std.testing.expectEqualStrings("d", absent.dir);
    try std.testing.expectEqual(2, absent.names.len);
    try std.testing.expect(try parseArgs(a, &.{}) == null);
    try std.testing.expect(try parseArgs(a, &.{"d"}) == null);
    try std.testing.expect(try parseArgs(a, &.{ "d", "p" }) == null);
    try std.testing.expect(try parseArgs(a, &.{ "d", "--tracked" }) == null);
    try std.testing.expect(try parseArgs(a, &.{ "d", "--tracked", "list" }) == null);
    try std.testing.expect(try parseArgs(a, &.{ "--absent", "d" }) == null);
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

/// A package `a` with a listed file, a listed nested file, a listed tree and an unlisted file, and a package `b` placed below it,
/// under `t`; the packages as `refresh` takes them, with absolute directories (it opens them from the cwd), allocated in `arena`.
fn fixture(arena: std.mem.Allocator, t: Dir) ![]const Package {
    const io = std.testing.io;
    try t.createDirPath(io, "a/src/deep");
    try t.writeFile(io, .{ .sub_path = "a/build.zig.zon", .data = ".{ .name = .a, .paths = .{ \"build.zig.zon\", \"src\", \"tools/one.zig\" } }" });
    try t.writeFile(io, .{ .sub_path = "a/src/deep/x.zig", .data = "x" });
    try t.writeFile(io, .{ .sub_path = "a/src/y.zig", .data = "y" });
    try t.createDirPath(io, "a/tools");
    try t.writeFile(io, .{ .sub_path = "a/tools/one.zig", .data = "one" });
    try t.writeFile(io, .{ .sub_path = "a/tools/other.zig", .data = "other" });
    try t.createDirPath(io, "b");
    try t.writeFile(io, .{ .sub_path = "b/build.zig.zon", .data = ".{ .paths = .{\"build.zig.zon\"} }" });
    const root = try t.realPathFileAlloc(io, ".", arena);
    const packages = try arena.alloc(Package, 2);
    packages[0] = .{ .src = try std.fs.path.join(arena, &.{ root, "a" }), .sub = "." };
    packages[1] = .{ .src = try std.fs.path.join(arena, &.{ root, "b" }), .sub = "tests/b" };
    return packages;
}

test "only the listed paths are copied and stale files go" {
    const io = std.testing.io;
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const packages = try fixture(arena.allocator(), tmp.dir);
    var out = try tmp.dir.createDirPathOpen(io, "out", .{});
    defer out.close(io);
    try refresh(std.testing.allocator, io, out, null, packages);
    try expectFile(out, "pkg/src/deep/x.zig", "x");
    try expectFile(out, "pkg/tools/one.zig", "one");
    try expectMissing(out, "pkg/tools/other.zig");
    try expectFile(out, "pkg/tests/b/build.zig.zon", ".{ .paths = .{\"build.zig.zon\"} }");

    try out.writeFile(io, .{ .sub_path = "pkg/stale.zig", .data = "stale" });
    try refresh(std.testing.allocator, io, out, null, packages);
    try expectMissing(out, "pkg/stale.zig");
}

test "with a tracked list, only the listed paths it names are copied" {
    const io = std.testing.io;
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const packages = try fixture(arena.allocator(), tmp.dir);
    // `src/y.zig` is untracked, `tools/other.zig` tracked but not in `.paths`; `b`'s manifest is named below its sub path.
    var tracked: Tracked = try .parse(std.testing.allocator, "build.zig.zon\x00src/deep/x.zig\x00tools/one.zig\x00tools/other.zig\x00tests/b/build.zig.zon\x00");
    defer tracked.deinit(std.testing.allocator);
    var out = try tmp.dir.createDirPathOpen(io, "out", .{});
    defer out.close(io);
    try refresh(std.testing.allocator, io, out, tracked, packages);
    try expectFile(out, "pkg/src/deep/x.zig", "x");
    try expectMissing(out, "pkg/src/y.zig");
    try expectFile(out, "pkg/tools/one.zig", "one");
    try expectMissing(out, "pkg/tools/other.zig");
    try expectFile(out, "pkg/tests/b/build.zig.zon", ".{ .paths = .{\"build.zig.zon\"} }");
}

test "--absent finds the entries that exist" {
    const io = std.testing.io;
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "pkg/fetched");
    var dir = try tmp.dir.openDir(io, "pkg", .{});
    defer dir.close(io);
    try std.testing.expectEqual(0, (try present(arena.allocator(), io, dir, &.{ "absent", "also-absent" })).len);
    const found = try present(arena.allocator(), io, dir, &.{ "absent", "fetched" });
    try std.testing.expectEqual(1, found.len);
    try std.testing.expectEqualStrings("fetched", found[0]);
}
