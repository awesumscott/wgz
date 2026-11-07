//! Test runner for `-Dgpu-impl=port` builds (simple mode: it is run, prints, and exits non-zero on failure).
//!
//! Called without arguments it checks `skips.zig` against the tests that exist, then runs every test that is not listed in its
//! own child process (this exe with `--only <index>`), so a test that reaches an unimplemented port function aborts only its
//! child and the parent reports it by name. Listed tests are skipped without running; the count is printed at the end.
//! `--list` prints the test names, `--try-skipped` also runs the listed tests (to find entries that can come off).
//! `WGZ_TEST_WRAPPER` (space-separated words, e.g. `kcov <options> <dir>`) is put before every child's command, so a tool that
//! cannot follow the exec of a child can wrap each one instead (`tools/coverage.sh` does this with kcov).
const std = @import("std");
const builtin = @import("builtin");
const skips = @import("skips.zig");

const Io = std.Io;

/// Child exit code for a test that returned `error.SkipZigTest`.
const exit_skip = 77;
/// Child exit code for a test that returned another error.
const exit_fail = 1;

pub fn main(init: std.process.Init.Minimal) !void {
    const gpa = std.heap.page_allocator;
    const args = try init.args.toSlice(gpa);
    var threaded: Io.Threaded = .init(gpa, .{ .argv0 = .init(init.args), .environ = init.environ });
    const io = threaded.io();
    const tests = builtin.test_functions;

    if (args.len >= 3 and std.mem.eql(u8, args[1], "--only")) {
        const idx = try std.fmt.parseInt(usize, args[2], 10);
        std.process.exit(runOne(tests[idx]));
    }

    var out_buf: [512]u8 = undefined;
    var out = Io.File.stdout().writer(io, &out_buf);
    const w = &out.interface;

    if (args.len >= 2 and std.mem.eql(u8, args[1], "--list")) {
        for (tests) |t| try w.print("{s}\n", .{t.name});
        return w.flush();
    }
    const try_skipped = args.len >= 2 and std.mem.eql(u8, args[1], "--try-skipped");

    const all = try gpa.dupe(skips.Entry, skips.entries); // runtime, so an empty list indexes like any other
    const list = skips.forOs(all, builtin.target.os.tag, try gpa.alloc(skips.Entry, all.len));
    const names = try gpa.alloc([]const u8, tests.len);
    for (tests, names) |t, *n| n.* = t.name;
    if (skips.validate(list, names)) |p| {
        switch (p) {
            .unknown_test => |i| try w.print("src/port/skips.zig: \"{s}\" names no test (typo or renamed test)\n", .{list[i].name}),
            .no_reason => |i| try w.print("src/port/skips.zig: \"{s}\" has no reason\n", .{list[i].name}),
            .duplicate => |i| try w.print("src/port/skips.zig: \"{s}\" is listed twice\n", .{list[i].name}),
        }
        try w.flush();
        std.process.exit(1);
    }

    const exe = try std.process.executablePathAlloc(io, gpa);
    const wrapper = init.environ.getAlloc(gpa, "WGZ_TEST_WRAPPER") catch "";
    var prefix: std.ArrayList([]const u8) = .empty;
    var words = std.mem.tokenizeScalar(u8, wrapper, ' ');
    while (words.next()) |word| try prefix.append(gpa, word);
    var passed: usize = 0;
    var skipped: usize = 0; // by the list
    var self_skipped: usize = 0; // error.SkipZigTest from the test itself
    var failed: usize = 0;
    for (tests, 0..) |t, i| {
        const listed = skips.find(list, t.name);
        if (listed != null and !try_skipped) {
            skipped += 1;
            continue;
        }
        var idx_buf: [20]u8 = undefined;
        const idx = std.fmt.bufPrint(&idx_buf, "{d}", .{i}) catch unreachable;
        const argv = try std.mem.concat(gpa, []const u8, &.{ prefix.items, &.{ exe, "--only", idx } });
        defer gpa.free(argv);
        const res = try std.process.run(gpa, io, .{ .argv = argv });
        const code: u8 = switch (res.term) {
            .exited => |c| c,
            else => 255,
        };
        if (code == 0) {
            passed += 1;
            if (listed) |e| try w.print("\"{s}\" passes but is listed as skipped ({s})\n", .{ t.name, e.reason });
        } else if (listed != null) {
            skipped += 1; // --try-skipped, still failing
        } else if (code == exit_skip) {
            self_skipped += 1;
        } else {
            failed += 1;
            if (skips.reachedPort(res.stderr)) |fn_name| {
                try w.print("FAIL \"{s}\" reached {s}, which the port does not implement; list it in src/port/skips.zig with a reason\n", .{ t.name, fn_name });
            } else {
                try w.print("FAIL \"{s}\"\n{s}\n", .{ t.name, res.stderr });
            }
        }
    }
    try w.print("port: {d} passed, {d} failed, {d} tests skipped, see src/port/skips.zig ({d} more skipped themselves)\n", .{ passed, failed, skipped, self_skipped });
    try w.flush();
    if (failed != 0) std.process.exit(1);
}

/// Runs one test in this process with a fresh testing allocator; returns the exit code for the parent.
fn runOne(t: std.builtin.TestFn) u8 {
    std.testing.allocator_instance = .init(std.heap.page_allocator, .{});
    std.testing.io_instance = .init(std.testing.allocator, .{});
    const code: u8 = if (t.func()) |_| 0 else |err| switch (err) {
        error.SkipZigTest => exit_skip,
        else => blk: {
            std.debug.print("error: {t}\n", .{err});
            break :blk exit_fail;
        },
    };
    if (std.testing.allocator_instance.deinit() != 0) return exit_fail;
    return code;
}
