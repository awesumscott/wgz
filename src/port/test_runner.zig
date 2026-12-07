//! Test runner for `-Dgpu-impl=port` builds (simple mode: it is run, prints, and exits non-zero on failure).
//!
//! Called without arguments it checks `skips.zig` against the tests that exist, then runs every test that is not listed in its
//! own child process (this exe with `--only <index>`), so a test that reaches an unimplemented port function aborts only its
//! child and the parent reports it by name. Listed tests are skipped without running; the count is printed at the end.
//! A test whose name declares a panic (`skips.expectedPanic`) passes only when its child dies with a panic whose message starts with it.
//! `--no-skips` ignores the skip list (an exe of tests that are not the wgz suite, such as the port's own unit tests).
//! `--list` prints the test names, `--try-skipped` also runs the listed tests (to find entries that can come off).
//! As under Zig's own runner, a test that logs an error fails, and only warnings and errors are printed.
//! `WGZ_TEST_WRAPPER` (space-separated words, e.g. `kcov <options> <dir>`) is put before every child's command, so a tool that
//! cannot follow the exec of a child can wrap each one instead (`tools/coverage.sh` does this with kcov).
const std = @import("std");
const builtin = @import("builtin");
const skips = @import("skips.zig");

const Io = std.Io;

/// Routes `std.log` through `log`, which counts errors.
pub const std_options: std.Options = .{ .logFn = log };

/// Errors logged by the test running in this process.
var log_err_count: usize = 0;

/// Zig's test runner's log function: counts `.err` messages and prints those at or above `std.testing.log_level`.
pub fn log(comptime level: std.log.Level, comptime scope: @EnumLiteral(), comptime format: []const u8, args: anytype) void {
    if (@backingInt(level) <= @backingInt(std.log.Level.err)) log_err_count +|= 1;
    if (@backingInt(level) <= @backingInt(std.testing.log_level)) {
        std.debug.print("[" ++ @tagName(scope) ++ "] (" ++ @tagName(level) ++ "): " ++ format ++ "\n", args);
    }
}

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
        std.process.exit(runOne(tests[idx], init.environ));
    }

    var out_buf: [512]u8 = undefined;
    var out = Io.File.stdout().writer(io, &out_buf);
    const w = &out.interface;

    if (args.len >= 2 and std.mem.eql(u8, args[1], "--list")) {
        for (tests) |t| try w.print("{s}\n", .{t.name});
        return w.flush();
    }
    var try_skipped = false;
    var no_skips = false;
    for (args[1..]) |a| {
        if (std.mem.eql(u8, a, "--try-skipped")) try_skipped = true;
        if (std.mem.eql(u8, a, "--no-skips")) no_skips = true;
    }

    const all = try gpa.dupe(skips.Entry, if (no_skips) &.{} else skips.entries); // runtime, so an empty list indexes like any other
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
        if (skips.expectedPanic(t.name)) |msg| {
            if (code == exit_skip) {
                self_skipped += 1;
            } else if (code != 0 and skips.diedWith(res.stderr, msg)) {
                passed += 1;
            } else {
                failed += 1;
                try w.print("FAIL \"{s}\" was declared to panic with \"{s}\" but {s}\n{s}\n", .{ t.name, msg, if (code == 0) "passed" else "died of something else:", if (code == 0) "" else res.stderr });
            }
        } else if (code == 0) {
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
    // A forced run says so, since its counts look like the 1.3 run's (`vulkan/device.zig`, `force_fallback`).
    const forced = init.environ.getAlloc(gpa, "WGZ_VK_FORCE_1_1") catch "";
    if (std.mem.eql(u8, forced, "1")) try w.print("port: every Vulkan device on the 1.1 path (WGZ_VK_FORCE_1_1=1)\n", .{});
    try w.print("port: {d} passed, {d} failed, {d} tests skipped, see src/port/skips.zig ({d} more skipped themselves)\n", .{ passed, failed, skipped, self_skipped });
    try w.flush();
    if (failed != 0) std.process.exit(1);
}

/// Runs one test in this process with a fresh testing allocator; returns the exit code for the parent. A test that logged an
/// error fails even if it returned normally.
fn runOne(t: std.builtin.TestFn, environ: std.process.Environ) u8 {
    std.testing.environ = environ;
    std.testing.allocator_instance = .init(std.heap.page_allocator, .{});
    std.testing.io_instance = .init(std.testing.allocator, .{ .environ = environ });
    const code: u8 = if (t.func()) |_| 0 else |err| switch (err) {
        error.SkipZigTest => exit_skip,
        else => blk: {
            std.debug.print("error: {t}\n", .{err});
            break :blk exit_fail;
        },
    };
    if (std.testing.allocator_instance.deinit() != 0) return exit_fail;
    if (code == 0 and log_err_count != 0) {
        std.debug.print("{d} errors were logged.\n", .{log_err_count});
        return exit_fail;
    }
    return code;
}
