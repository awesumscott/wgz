//! Line coverage (kcov over the Debug LLVM-backend test exes) for `src/`, and the `coverage-baseline.json` ratchet.
//! `zig build coverage` runs the wgpu-native suite (WGSL and SPIR-V shaders), the Zig port's suite (per-test child processes), the port's unit tests,
//! the skip-list tests and spirv-val over the emitter's output, and merges them; the numbers here are the merge's.
//! Run through `tools/coverage.sh [--check|--update [--force]]`, which sets the environment below and runs this file.
//!
//! - no flag: build, run under kcov and report.
//! - a leftover kcov on the output directory, or another run holding `<out>.lock`, fails the run at once instead of stalling it.
//! - `--check`: also fail when line coverage is more than `tolerance` below the baseline or fewer tests passed.
//! - `--update`: also rewrite the baseline, unless coverage is below it and `--force` is absent.
//!
//! Environment: `COV_ROOT` (repo root, default the current directory), `COV_OUT` (kcov output, default
//! `$HOME/.cache/wgz-coverage`), `ZIG` (default `zig` on PATH).
const std = @import("std");

/// How far below the baseline `--check` tolerates, in percentage points.
pub const tolerance = 0.1;

/// Printed after every report and stored in the baseline.
pub const notes = [_][]const u8{
    "Unmeasured by construction: Windows-only code (test-windows, D3D12/win32 surfaces), Android-only and web/wasm-only code.",
    "kcov sees only code compiled into the Linux Debug test exes (wgpu-native suite in both shader formats, port suite on lavapipe, port unit tests, skip list, spirv-val), so files absent from the per-file list are not measured at all.",
    "*_tests.zig files and the port test runner are excluded, inline `test` blocks still count; line coverage only (Zig 0.17 has no branch instrumentation).",
    "Tests passed is the sum over the runs, so a test the wgpu-native and the port suites both run counts twice.",
};

/// Test counts from the test runner's summary line.
pub const Tests = struct { passed: u64, skipped: u64, failed: u64 };

/// Covered and total lines of one source file.
pub const FileCov = struct { name: []const u8, covered: u64, total: u64 };

/// The measurement: kcov's lines restricted to `src/`, the test counts and the `src/` files kcov did not see.
pub const Result = struct {
    percent: f64,
    covered: u64,
    total: u64,
    tests: Tests,
    files: []const FileCov,
    not_measured: []const []const u8,
};

/// The parts of the stored baseline the ratchet compares.
pub const Baseline = struct { percent: f64, passed: u64 };

fn lastNumbers(text: []const u8, comptime n: usize, comptime pattern: []const []const u8) ?[n]u64 {
    // Finds the last occurrence of `<num><pattern[0]><num><pattern[1]>...`, numbers being runs of digits.
    var found: ?[n]u64 = null;
    var i: usize = 0;
    while (i < text.len) : (i += 1) {
        if (!std.ascii.isDigit(text[i]) or (i > 0 and std.ascii.isDigit(text[i - 1]))) continue;
        var j = i;
        var vals: [n]u64 = undefined;
        var ok = true;
        inline for (0..n) |k| {
            const s = j;
            while (j < text.len and std.ascii.isDigit(text[j])) j += 1;
            if (j == s) {
                ok = false;
            } else {
                vals[k] = std.fmt.parseInt(u64, text[s..j], 10) catch 0;
                if (!std.mem.startsWith(u8, text[j..], pattern[k])) ok = false else j += pattern[k].len;
            }
            if (!ok) break;
        }
        if (ok) found = vals;
    }
    return found;
}

/// The sum of the test counts over every summary line in `text`: one per exe run (`N passed; N skipped; N failed.` or
/// `All N tests passed.` from the default runner, `port: N passed, N failed, N tests skipped, ... (N more skipped themselves)`
/// from the port runner). Null when no line is a summary.
pub fn parseTestSummary(text: []const u8) ?Tests {
    var sum: Tests = .{ .passed = 0, .skipped = 0, .failed = 0 };
    var any = false;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "port: ")) {
            if (lastNumbers(line, 3, &.{ " passed, ", " failed, ", " tests skipped" })) |v| {
                const own = lastNumbers(line, 1, &.{" more skipped themselves"}) orelse .{0};
                sum = .{ .passed = sum.passed + v[0], .skipped = sum.skipped + v[2] + own[0], .failed = sum.failed + v[1] };
                any = true;
            }
        } else if (lastNumbers(line, 3, &.{ " passed; ", " skipped; ", " failed" })) |v| {
            sum = .{ .passed = sum.passed + v[0], .skipped = sum.skipped + v[1], .failed = sum.failed + v[2] };
            any = true;
        } else if (std.mem.startsWith(u8, line, "All ")) {
            if (lastNumbers(line[4..], 1, &.{" tests passed"})) |v| {
                sum.passed += v[0];
                any = true;
            }
        }
    }
    return if (any) sum else null;
}

/// Whether `cmdline` (a `/proc/<pid>/cmdline`, NUL-separated) is a kcov working on `out` or below it.
pub fn isKcovOn(cmdline: []const u8, out: []const u8) bool {
    var args = std.mem.splitScalar(u8, cmdline, 0);
    const exe = args.next() orelse return false;
    if (!std.mem.eql(u8, std.fs.path.basename(exe), "kcov")) return false;
    while (args.next()) |a| {
        if (std.mem.startsWith(u8, a, out) and (a.len == out.len or a[out.len] == '/')) return true;
    }
    return false;
}

fn jsonNum(v: ?std.json.Value) u64 {
    const x = v orelse return 0;
    return switch (x) {
        .integer => |i| @intCast(i),
        .float => |f| @intFromFloat(f),
        .string, .number_string => |s| std.fmt.parseInt(u64, s, 10) catch 0,
        else => 0,
    };
}

/// Total lines in one kcov `coverage.json`.
pub fn kcovTotal(arena: std.mem.Allocator, json: []const u8) !u64 {
    const root = try std.json.parseFromSliceLeaky(std.json.Value, arena, json, .{});
    return jsonNum(root.object.get("total_lines"));
}

/// The `src/` files of one kcov `coverage.json`, names relative to `src_prefix` (the absolute `src/` path with a trailing `/`),
/// in kcov's order.
pub fn kcovFiles(arena: std.mem.Allocator, json: []const u8, src_prefix: []const u8) ![]FileCov {
    const root = try std.json.parseFromSliceLeaky(std.json.Value, arena, json, .{});
    var out: std.ArrayList(FileCov) = .empty;
    const files = root.object.get("files") orelse return out.items;
    for (files.array.items) |f| {
        const name = f.object.get("file").?.string;
        if (!std.mem.startsWith(u8, name, src_prefix)) continue;
        try out.append(arena, .{
            .name = name[src_prefix.len..],
            .covered = jsonNum(f.object.get("covered_lines")),
            .total = jsonNum(f.object.get("total_lines")),
        });
    }
    return out.items;
}

/// `round(100 * covered / total, 2)`, 0 when `total` is 0.
pub fn percentOf(covered: u64, total: u64) f64 {
    if (total == 0) return 0.0;
    return @round(10000.0 * @as(f64, @floatFromInt(covered)) / @as(f64, @floatFromInt(total))) / 100.0;
}

/// Assembles the result from the measured `files`, the test counts and the `src/` `.zig` files on disk (`on_disk`,
/// relative to `src/`) that kcov did not see (`_tests.zig` files and `test_runner.zig` excluded).
pub fn buildResult(arena: std.mem.Allocator, files: []const FileCov, tests: Tests, on_disk: []const []const u8) !Result {
    var cov: u64 = 0;
    var tot: u64 = 0;
    for (files) |f| {
        cov += f.covered;
        tot += f.total;
    }
    var absent: std.ArrayList([]const u8) = .empty;
    for (on_disk) |rel| {
        if (!std.mem.endsWith(u8, rel, ".zig") or std.mem.endsWith(u8, rel, "_tests.zig") or std.mem.endsWith(u8, rel, "test_runner.zig")) continue;
        const seen = for (files) |f| {
            if (std.mem.eql(u8, f.name, rel)) break true;
        } else false;
        if (!seen) try absent.append(arena, rel);
    }
    std.mem.sort([]const u8, absent.items, {}, struct {
        fn lt(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.lt);
    return .{ .percent = percentOf(cov, tot), .covered = cov, .total = tot, .tests = tests, .files = files, .not_measured = absent.items };
}

/// Writes the coverage report: header, per-file lines worst first, unmeasured files, then the notes.
pub fn writeReport(arena: std.mem.Allocator, w: *std.Io.Writer, r: Result) !void {
    try w.print("\n== {d:.2}% lines ({d}/{d})  tests: {d} passed, {d} skipped, {d} failed\n", .{ r.percent, r.covered, r.total, r.tests.passed, r.tests.skipped, r.tests.failed });
    const sorted = try arena.dupe(FileCov, r.files);
    std.sort.insertion(FileCov, sorted, {}, struct {
        fn lt(_: void, a: FileCov, b: FileCov) bool {
            return @as(i64, @intCast(a.covered)) - @as(i64, @intCast(a.total)) < @as(i64, @intCast(b.covered)) - @as(i64, @intCast(b.total));
        }
    }.lt);
    for (sorted) |f| {
        const pct: f64 = if (f.total == 0) 100.0 else 100.0 * @as(f64, @floatFromInt(f.covered)) / @as(f64, @floatFromInt(f.total));
        try w.print("  {d:>6.2}%  {d:>4} uncovered  {s}\n", .{ pct, f.total - f.covered, f.name });
    }
    if (r.not_measured.len != 0) {
        try w.writeAll("  not compiled on Linux (unmeasured): ");
        for (r.not_measured, 0..) |n, i| try w.print("{s}{s}", .{ if (i == 0) "" else ", ", n });
        try w.writeAll("\n");
    }
}

/// The reasons `--check` fails for `r` against `b` (null baseline: none recorded), in the order reported.
pub fn checkFailures(arena: std.mem.Allocator, r: Result, b: ?Baseline) ![]const []const u8 {
    var bad: std.ArrayList([]const u8) = .empty;
    const base = b orelse {
        try bad.append(arena, "no baseline");
        return bad.items;
    };
    if (r.percent < base.percent - tolerance) {
        try bad.append(arena, try std.fmt.allocPrint(arena, "line coverage {d:.2}% is below baseline {d:.2}% (tolerance {d:.1})", .{ r.percent, base.percent, tolerance }));
    }
    if (r.tests.passed < base.passed) {
        try bad.append(arena, try std.fmt.allocPrint(arena, "{d} tests passed, baseline ran {d}", .{ r.tests.passed, base.passed }));
    }
    return bad.items;
}

/// Whether `--update` may overwrite the baseline: always with `force`, else only when there is none or coverage did not drop.
pub fn mayUpdate(percent: f64, b: ?Baseline, force: bool) bool {
    const base = b orelse return true;
    return force or percent >= base.percent;
}

fn writeFloat(w: *std.Io.Writer, v: f64) !void {
    // Shortest round-trip form, always with a fractional part (JSON number as Python wrote it: 100.0, 99.82).
    var buf: [64]u8 = undefined;
    const s = try std.fmt.bufPrint(&buf, "{d}", .{v});
    try w.writeAll(s);
    if (std.mem.indexOfScalar(u8, s, '.') == null) try w.writeAll(".0");
}

fn writeString(w: *std.Io.Writer, s: []const u8) !void {
    try std.json.Stringify.encodeJsonString(s, .{}, w);
}

/// Writes the baseline file for `r`: tab-indented JSON ending in a newline, files sorted by name.
pub fn writeBaseline(arena: std.mem.Allocator, w: *std.Io.Writer, r: Result) !void {
    try w.writeAll("{\n\t\"coverage\": {\n\t\t\"percent\": ");
    try writeFloat(w, r.percent);
    try w.print(",\n\t\t\"covered\": {d},\n\t\t\"total\": {d},\n", .{ r.covered, r.total });
    try w.print("\t\t\"tests\": {{\n\t\t\t\"passed\": {d},\n\t\t\t\"skipped\": {d},\n\t\t\t\"failed\": {d}\n\t\t}},\n", .{ r.tests.passed, r.tests.skipped, r.tests.failed });
    try w.writeAll("\t\t\"files\": {");
    const by_name = try arena.dupe(FileCov, r.files);
    std.mem.sort(FileCov, by_name, {}, struct {
        fn lt(_: void, a: FileCov, b: FileCov) bool {
            return std.mem.lessThan(u8, a.name, b.name);
        }
    }.lt);
    for (by_name, 0..) |f, i| {
        try w.writeAll(if (i == 0) "\n\t\t\t" else ",\n\t\t\t");
        try writeString(w, f.name);
        try w.writeAll(": ");
        try writeFloat(w, if (f.total == 0) 100.0 else percentOf(f.covered, f.total));
    }
    try w.writeAll(if (by_name.len == 0) "},\n" else "\n\t\t},\n");
    try w.writeAll("\t\t\"not_measured_files\": [");
    for (r.not_measured, 0..) |n, i| {
        try w.writeAll(if (i == 0) "\n\t\t\t" else ",\n\t\t\t");
        try writeString(w, n);
    }
    try w.writeAll(if (r.not_measured.len == 0) "]\n" else "\n\t\t]\n");
    try w.writeAll("\t},\n\t\"notes\": [");
    for (notes, 0..) |n, i| {
        try w.writeAll(if (i == 0) "\n\t\t" else ",\n\t\t");
        try writeString(w, n);
    }
    try w.writeAll("\n\t],\n\t\"tolerance\": ");
    try writeFloat(w, tolerance);
    try w.writeAll("\n}\n");
}

/// Reads the ratchet values out of a baseline file's text; null when the text has no `coverage` object.
pub fn parseBaseline(arena: std.mem.Allocator, text: []const u8) !?Baseline {
    const root = try std.json.parseFromSliceLeaky(std.json.Value, arena, text, .{});
    const cov = (root.object.get("coverage") orelse return null).object;
    const percent: f64 = switch (cov.get("percent") orelse return null) {
        .float => |f| f,
        .integer => |i| @floatFromInt(i),
        else => return null,
    };
    const tests = (cov.get("tests") orelse return null).object;
    return .{ .percent = percent, .passed = jsonNum(tests.get("passed")) };
}

/// The pid of a running kcov working on `out`, if any (a leftover from an interrupted run).
fn strayKcov(arena: std.mem.Allocator, io: std.Io, out: []const u8) !?[]const u8 {
    var proc = std.Io.Dir.openDirAbsolute(io, "/proc", .{ .iterate = true }) catch return null; // no /proc: nothing to check
    defer proc.close(io);
    var it = proc.iterate();
    while (try it.next(io)) |e| {
        if (e.kind != .directory or e.name.len == 0 or !std.ascii.isDigit(e.name[0])) continue;
        const path = try std.fmt.allocPrint(arena, "/proc/{s}/cmdline", .{e.name});
        // /proc files report size 0, so read them as a stream.
        const file = std.Io.Dir.cwd().openFile(io, path, .{}) catch continue; // exited meanwhile
        defer file.close(io);
        var rbuf: [512]u8 = undefined;
        var fr = file.readerStreaming(io, &rbuf);
        const cmd = fr.interface.allocRemaining(arena, .limited(1 << 16)) catch continue;
        if (isKcovOn(cmd, out)) return try arena.dupe(u8, e.name);
    }
    return null;
}

const Mode = enum { report, check, update };

/// The failed tests in a build's output, each with the lines that follow it up to the next test or 12 lines: Zig's runner
/// writes `N/M name...FAIL (Error)` and the port runner `FAIL "name"`.
fn failures(arena: std.mem.Allocator, text: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var it = std.mem.splitScalar(u8, text, '\n');
    var after: usize = 0;
    while (it.next()) |line| {
        const failed = std.mem.indexOf(u8, line, "...FAIL") != null or std.mem.startsWith(u8, line, "FAIL ");
        const next_test = std.mem.indexOf(u8, line, "...") != null and std.mem.indexOfScalar(u8, line, '/') != null;
        if (failed) {
            after = 12;
        } else if (next_test or after == 0) {
            after = 0;
            continue;
        } else after -= 1;
        try out.appendSlice(arena, line);
        try out.append(arena, '\n');
    }
    return out.items;
}

/// Runs the build under kcov and measures; returns the result and, when the run is unusable, why.
fn measure(arena: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, root: []const u8, out: []const u8) !struct { ?Result, ?[]const u8 } {
    const cwd = std.Io.Dir.cwd();
    if (try strayKcov(arena, io, out)) |pid| {
        return .{ null, try std.fmt.allocPrint(arena, "a kcov (pid {s}) is still running on {s}; kill it (kill {s}) and rerun", .{ pid, out, pid }) };
    }
    cwd.deleteTree(io, out) catch {};
    try cwd.createDirPath(io, out);
    const zig = env.get("ZIG") orelse "zig";
    const opt = try std.fmt.allocPrint(arena, "-Dcoverage-out={s}", .{out});
    const p = try std.process.run(arena, io, .{ .argv = &.{ zig, "build", "coverage", opt }, .cwd = .{ .path = root } });
    const text = try std.mem.concat(arena, u8, &.{ p.stdout, p.stderr });
    const tests = parseTestSummary(text) orelse {
        try std.Io.File.stderr().writeStreamingAll(io, text[text.len -| 3000..]);
        return .{ null, "no test summary line (tests did not run under kcov)" };
    };

    const path = try std.fmt.allocPrint(arena, "{s}/merged/kcov-merged/coverage.json", .{out});
    const best = cwd.readFileAlloc(io, path, arena, .unlimited) catch {
        // The merge runs only after every run passed, so the build's output says which one failed. Its tail may come from a
        // later suite, so the failed tests are printed first.
        try std.Io.File.stderr().writeStreamingAll(io, try failures(arena, text));
        try std.Io.File.stderr().writeStreamingAll(io, text[text.len -| 3000..]);
        return .{ null, "kcov wrote no merged coverage.json" };
    };
    if (try kcovTotal(arena, best) == 0) return .{ null, "kcov recorded no lines" };

    const src = try std.fmt.allocPrint(arena, "{s}/src/", .{root});
    const files = try kcovFiles(arena, best, src);
    var on_disk: std.ArrayList([]const u8) = .empty;
    var src_dir = try cwd.openDir(io, src, .{ .iterate = true });
    defer src_dir.close(io);
    var walker = try src_dir.walk(arena);
    defer walker.deinit();
    while (try walker.next(io)) |e| if (e.kind == .file) try on_disk.append(arena, try arena.dupe(u8, e.path));
    const r = try buildResult(arena, files, tests, on_disk.items);
    if (tests.failed != 0 or exitCode(p.term) != 0) {
        return .{ r, try std.fmt.allocPrint(arena, "tests failed under kcov (exit {d})", .{exitCode(p.term)}) };
    }
    return .{ r, null };
}

fn exitCode(t: std.process.Child.Term) u8 {
    return switch (t) {
        .exited => |c| c,
        else => 1,
    };
}

/// Entry point; see the file doc for usage.
pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    const env = init.environ_map;
    const args = try init.minimal.args.toSlice(arena);
    var mode: Mode = .report;
    var force = false;
    for (args[1..]) |a| {
        if (std.mem.eql(u8, a, "--check")) mode = .check;
        if (std.mem.eql(u8, a, "--update") and mode != .check) mode = .update;
        if (std.mem.eql(u8, a, "--force")) force = true;
    }
    const cwd = std.Io.Dir.cwd();
    const root = env.get("COV_ROOT") orelse try cwd.realPathFileAlloc(io, ".", arena);
    const out = env.get("COV_OUT") orelse try std.fmt.allocPrint(arena, "{s}/.cache/wgz-coverage", .{env.get("HOME") orelse "."});
    const base_path = try std.fmt.allocPrint(arena, "{s}/coverage-baseline.json", .{root});

    var buf: std.Io.Writer.Allocating = .init(arena);
    const w = &buf.writer;
    const stdout = std.Io.File.stdout();
    // Held until the process exits: a second run on the same output directory would delete it under the first.
    const lock_path = try std.fmt.allocPrint(arena, "{s}.lock", .{out});
    if (std.fs.path.dirname(out)) |parent| try cwd.createDirPath(io, parent);
    const lock_file = try cwd.createFile(io, lock_path, .{ .truncate = false });
    if (!try lock_file.tryLock(io, .exclusive)) {
        try stdout.writeStreamingAll(io, "ERROR another tools/coverage.sh run is using this output directory (lock held)\n");
        std.process.exit(1);
    }
    try stdout.writeStreamingAll(io, "== building and running under kcov ...\n");
    const result, const err = try measure(arena, io, env, root, out);
    if (result) |r| try writeReport(arena, w, r);
    try w.writeAll("\n");
    for (notes) |n| try w.print("note: {s}\n", .{n});
    if (err) |e| {
        try w.print("ERROR {s}\n", .{e});
        try stdout.writeStreamingAll(io, buf.written());
        std.process.exit(1);
    }
    const r = result.?;

    const base_text: ?[]const u8 = cwd.readFileAlloc(io, base_path, arena, .unlimited) catch null;
    const baseline: ?Baseline = if (base_text) |t| try parseBaseline(arena, t) else null;
    switch (mode) {
        .report => {},
        .check => {
            const bad = try checkFailures(arena, r, baseline);
            for (bad) |m| try w.print("FAIL {s}\n", .{m});
            if (bad.len != 0) {
                try stdout.writeStreamingAll(io, buf.written());
                std.process.exit(1);
            }
            try w.print("check ok: {d:.2}%\n", .{r.percent});
        },
        .update => if (!mayUpdate(r.percent, baseline, force)) {
            try w.print("skip: {d:.2}% is below baseline {d:.2}% (use --force to lower it)\n", .{ r.percent, baseline.?.percent });
        } else {
            var file: std.Io.Writer.Allocating = .init(arena);
            try writeBaseline(arena, &file.writer, r);
            try cwd.writeFile(io, .{ .sub_path = base_path, .data = file.written() });
            try w.print("wrote {s}\n", .{base_path});
        },
    }
    try stdout.writeStreamingAll(io, buf.written());
}

test "failures: failed tests of both runners with what follows, and nothing of the passing ones" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const text = "1/3 a.test.x...OK\n2/3 a.test.y...FAIL (TestUnexpectedResult)\nexpected 1, found 2\n3/3 a.test.z...OK\n" ++
        "noise\nFAIL \"p\"\nwhy\nport: 1 passed, 1 failed, 0 tests skipped\n";
    try std.testing.expectEqualStrings("2/3 a.test.y...FAIL (TestUnexpectedResult)\nexpected 1, found 2\nFAIL \"p\"\nwhy\n" ++
        "port: 1 passed, 1 failed, 0 tests skipped\n\n", try failures(arena.allocator(), text));
    try std.testing.expectEqualStrings("", try failures(arena.allocator(), "1/1 a.test.x...OK\nAll 1 tests passed.\n"));
}

test "summary lines of every run are summed, in all three runner forms" {
    const t = parseTestSummary("noise\n3 passed; 1 skipped; 0 failed.\nmore\n59 passed; 2 skipped; 4 failed.\n" ++
        "All 12 tests passed.\nport: 155 passed, 2 failed, 25 tests skipped, see src/port/skips.zig (1 more skipped themselves)\n").?;
    try std.testing.expectEqual(Tests{ .passed = 3 + 59 + 12 + 155, .skipped = 1 + 2 + 25 + 1, .failed = 4 + 2 }, t);
}

test "summary lines: a lone all-passed line counts and prose or nothing does not" {
    try std.testing.expectEqual(Tests{ .passed = 7, .skipped = 0, .failed = 0 }, parseTestSummary("blah\nAll 7 tests passed.\n").?);
    try std.testing.expect(parseTestSummary("All tests passed. 5 passed") == null);
    try std.testing.expect(parseTestSummary("port: nothing useful") == null);
    try std.testing.expect(parseTestSummary("") == null);
}

test "a kcov command line is recognised by its program and the directory it writes" {
    try std.testing.expect(isKcovOn("/usr/bin/kcov\x00--include-path=/r/src\x00/o/wgz\x00/r/.zig-cache/test\x00", "/o"));
    try std.testing.expect(isKcovOn("kcov\x00/o\x00t", "/o"));
    try std.testing.expect(!isKcovOn("kcov\x00/other\x00t", "/o"));
    try std.testing.expect(!isKcovOn("kcov\x00/o2/x\x00t", "/o"));
    try std.testing.expect(!isKcovOn("zig\x00build\x00/o/x", "/o"));
    try std.testing.expect(!isKcovOn("", "/o"));
}

test "kcov json: numbers may be strings, only src files count and their names are relative" {
    var ar: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer ar.deinit();
    const json =
        \\{"total_lines": "30", "files": [
        \\ {"file": "/r/src/a.zig", "covered_lines": "8", "total_lines": "10"},
        \\ {"file": "/lib/std/x.zig", "covered_lines": 1, "total_lines": 2},
        \\ {"file": "/r/src/web/b.zig", "covered_lines": 5, "total_lines": 5}]}
    ;
    try std.testing.expectEqual(@as(u64, 30), try kcovTotal(ar.allocator(), json));
    const files = try kcovFiles(ar.allocator(), json, "/r/src/");
    try std.testing.expectEqual(@as(usize, 2), files.len);
    try std.testing.expectEqualStrings("a.zig", files[0].name);
    try std.testing.expectEqual(@as(u64, 8), files[0].covered);
    try std.testing.expectEqualStrings("web/b.zig", files[1].name);
}

test "percent rounds to two places" {
    try std.testing.expectEqual(@as(f64, 99.83), percentOf(1173, 1175));
    try std.testing.expectEqual(@as(f64, 100.0), percentOf(3, 3));
    try std.testing.expectEqual(@as(f64, 0.0), percentOf(0, 0));
}

fn sample(arena: std.mem.Allocator) !Result {
    const files = try arena.dupe(FileCov, &.{
        .{ .name = "b.zig", .covered = 5, .total = 5 },
        .{ .name = "a.zig", .covered = 8, .total = 10 },
    });
    return buildResult(arena, files, .{ .passed = 59, .skipped = 2, .failed = 0 }, &.{ "a.zig", "b.zig", "z.zig", "b_tests.zig", "port/test_runner.zig", "web/w.zig", "readme.md" });
}

test "result totals, and src zig files kcov missed (not tests or the test runner) are listed sorted" {
    var ar: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer ar.deinit();
    const r = try sample(ar.allocator());
    try std.testing.expectEqual(@as(u64, 13), r.covered);
    try std.testing.expectEqual(@as(u64, 15), r.total);
    try std.testing.expectEqual(@as(f64, 86.67), r.percent);
    try std.testing.expectEqual(@as(usize, 2), r.not_measured.len);
    try std.testing.expectEqualStrings("web/w.zig", r.not_measured[0]);
    try std.testing.expectEqualStrings("z.zig", r.not_measured[1]);
}

test "report lists the worst file first" {
    var ar: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer ar.deinit();
    var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();
    try writeReport(ar.allocator(), &aw.writer, try sample(ar.allocator()));
    try std.testing.expectEqualStrings(
        "\n== 86.67% lines (13/15)  tests: 59 passed, 2 skipped, 0 failed\n" ++
            "   80.00%     2 uncovered  a.zig\n" ++
            "  100.00%     0 uncovered  b.zig\n" ++
            "  not compiled on Linux (unmeasured): web/w.zig, z.zig\n",
        aw.written(),
    );
}

test "check: tolerance, test count and missing baseline" {
    var ar: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try sample(a); // 86.67%, 59 passed
    try std.testing.expectEqual(@as(usize, 0), (try checkFailures(a, r, .{ .percent = 86.67, .passed = 59 })).len);
    try std.testing.expectEqual(@as(usize, 0), (try checkFailures(a, r, .{ .percent = 86.77, .passed = 59 })).len); // exactly on the tolerance
    const low = try checkFailures(a, r, .{ .percent = 90.0, .passed = 60 });
    try std.testing.expectEqual(@as(usize, 2), low.len);
    try std.testing.expectEqualStrings("line coverage 86.67% is below baseline 90.00% (tolerance 0.1)", low[0]);
    try std.testing.expectEqualStrings("59 tests passed, baseline ran 60", low[1]);
    const none = try checkFailures(a, r, null);
    try std.testing.expectEqualStrings("no baseline", none[0]);
}

test "update only raises unless forced" {
    try std.testing.expect(mayUpdate(50.0, null, false));
    try std.testing.expect(mayUpdate(90.0, .{ .percent = 90.0, .passed = 1 }, false));
    try std.testing.expect(mayUpdate(91.0, .{ .percent = 90.0, .passed = 1 }, false));
    try std.testing.expect(!mayUpdate(89.99, .{ .percent = 90.0, .passed = 1 }, false));
    try std.testing.expect(mayUpdate(10.0, .{ .percent = 90.0, .passed = 1 }, true));
}

test "baseline text round-trips through parseBaseline and keeps the committed layout" {
    var ar: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    var aw: std.Io.Writer.Allocating = .init(a);
    try writeBaseline(a, &aw.writer, try sample(a));
    const text = aw.written();
    const b = (try parseBaseline(a, text)).?;
    try std.testing.expectEqual(@as(f64, 86.67), b.percent);
    try std.testing.expectEqual(@as(u64, 59), b.passed);
    try std.testing.expect(std.mem.startsWith(u8, text, "{\n\t\"coverage\": {\n\t\t\"percent\": 86.67,\n"));
    try std.testing.expect(std.mem.indexOf(u8, text, "\t\t\t\"a.zig\": 80.0,\n\t\t\t\"b.zig\": 100.0\n\t\t},\n") != null);
    try std.testing.expect(std.mem.endsWith(u8, text, "\t\"tolerance\": 0.1\n}\n"));
}

test "a baseline without a coverage object parses as none" {
    var ar: std.heap.ArenaAllocator = .init(std.testing.allocator);
    try std.testing.expect((try parseBaseline(ar.allocator(), "{}")) == null);
    ar.deinit();
}
