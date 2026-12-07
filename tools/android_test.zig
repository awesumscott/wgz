//! `android_test`: runs a headless test exe on an Android device or emulator over `adb` (the `test-android` step, docs/design/android.md,
//! "Tests"). No APK: the exe is pushed to `/data/local/tmp` and run with `adb shell`. With `--apk` it installs and starts an APK
//! instead and waits for a line in logcat (`test-android-apk`).
//!
//! usage: android_test [--platform-tools <dir>] (--exe <abi> <path>)...
//!        android_test [--platform-tools <dir>] --apk <path> <package> <log tag> <text>
//!
//! `adb` is `<dir>/adb` (or `adb.exe`) when `--platform-tools` is given; otherwise the pinned default directory when it holds one,
//! else the first on `PATH`. The device is `ANDROID_SERIAL` when set, else the only one attached. The exe run is the first of the
//! device's ABIs (`ro.product.cpu.abilist`, in its order) that one was given for. Prints the lines of the run that are not a passing
//! test, then `<model> (<abi>, API <n>): <p> passed, <s> skipped, <f> failed`; `WGZ_VK_FORCE_1_1=1` on the host is passed on to
//! the exe (the port's Vulkan 1.1 path on any device). Exits non-zero when anything failed, the exe
//! died, or no `adb`, device or matching ABI was found, naming which. An APK is installed (`-r -t`), its `NativeActivity` started,
//! and logcat read for up to `log_wait_ms` until a line under `<log tag>` holds `<text>`; then the app is stopped.
const std = @import("std");
const builtin = @import("builtin");

const Allocator = std.mem.Allocator;

/// Where the exe goes on the device: writable by `adb shell` and executable.
const remote_dir = "/data/local/tmp/wgz-test";

/// An Android ABI a test exe is built for.
pub const Abi = enum {
    x86_64,
    arm64,

    /// The ABI's name in `ro.product.cpu.abilist`.
    pub fn androidName(a: Abi) []const u8 {
        return switch (a) {
            .x86_64 => "x86_64",
            .arm64 => "arm64-v8a",
        };
    }
};

/// The counts a run of the test exe ends with.
pub const Summary = struct {
    passed: usize,
    skipped: usize,
    failed: usize,
};

/// The counts from the last summary line in `out`, the output of a test exe built with Zig's runner (`All N tests passed.`,
/// `P passed; S skipped; F failed.`) or the port's (`port: P passed, F failed, S tests skipped, ... (X more skipped themselves)`,
/// where both kinds of skip are counted as skipped); null when it has none (the exe died first).
pub fn parseSummary(out: []const u8) ?Summary {
    var found: ?Summary = null;
    var lines = std.mem.splitScalar(u8, out, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (summaryLine(line)) |s| found = s;
    }
    return found;
}

fn summaryLine(line: []const u8) ?Summary {
    var n: [4]usize = undefined;
    if (scan(line, &.{ "All ", " tests passed." }, n[0..1])) return .{ .passed = n[0], .skipped = 0, .failed = 0 };
    if (scan(line, &.{ "", " passed; ", " skipped; ", " failed." }, n[0..3])) return .{ .passed = n[0], .skipped = n[1], .failed = n[2] };
    if (scan(line, &.{ "port: ", " passed, ", " failed, ", " tests skipped, see src/port/skips.zig (", " more skipped themselves)" }, n[0..4])) {
        return .{ .passed = n[0], .failed = n[1], .skipped = n[2] + n[3] };
    }
    return null;
}

/// Whether `line` is `parts[0]`, a decimal, `parts[1]`, a decimal, ... `parts[parts.len - 1]` exactly; the numbers go to `nums`.
fn scan(line: []const u8, parts: []const []const u8, nums: []usize) bool {
    std.debug.assert(parts.len == nums.len + 1);
    var rest = line;
    for (parts, 0..) |p, i| {
        if (!std.mem.startsWith(u8, rest, p)) return false;
        rest = rest[p.len..];
        if (i == nums.len) return rest.len == 0;
        const digits = for (rest, 0..) |ch, k| {
            if (!std.ascii.isDigit(ch)) break k;
        } else rest.len;
        if (digits == 0) return false;
        nums[i] = std.fmt.parseInt(usize, rest[0..digits], 10) catch return false;
        rest = rest[digits..];
    }
    unreachable;
}

/// Whether `line` reports a passing test (`i/n name...OK`), which the step leaves out of what it prints.
pub fn isPassLine(line: []const u8) bool {
    const l = std.mem.trimEnd(u8, line, "\r");
    if (!std.mem.endsWith(u8, l, "...OK")) return false;
    const slash = std.mem.indexOfScalar(u8, l, '/') orelse return false;
    for (l[0..slash]) |ch| if (!std.ascii.isDigit(ch)) return false;
    return slash != 0;
}

/// One line of `adb devices`.
pub const Device = struct {
    serial: []const u8,
    /// `device` when usable; otherwise `offline`, `unauthorized` and the like.
    state: []const u8,
};

/// The devices `adb devices` lists in `out` (slices of it, in `buf`); the header and `*` daemon lines are skipped.
pub fn parseDevices(out: []const u8, buf: []Device) []Device {
    var n: usize = 0;
    var lines = std.mem.splitScalar(u8, out, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \r");
        if (line.len == 0 or line[0] == '*' or std.mem.startsWith(u8, line, "List of devices")) continue;
        var words = std.mem.tokenizeAny(u8, line, " \t");
        const serial = words.next() orelse continue;
        const state = words.next() orelse continue;
        if (n == buf.len) break;
        buf[n] = .{ .serial = serial, .state = state };
        n += 1;
    }
    return buf[0..n];
}

/// Which device to use, or why none can be.
pub const Choice = union(enum) {
    serial: []const u8,
    /// Nothing is listed at all.
    none,
    /// Devices are listed but none is usable; the first such one.
    not_ready: Device,
    /// `ANDROID_SERIAL` names a device that is not listed in state `device`.
    serial_missing: []const u8,
    /// Several are usable and `ANDROID_SERIAL` does not say which.
    several,
};

/// The device to run on among `devices`: `wanted` (`ANDROID_SERIAL`) when set, else the only usable one.
pub fn chooseDevice(devices: []const Device, wanted: ?[]const u8) Choice {
    if (wanted) |w| {
        for (devices) |d| if (std.mem.eql(u8, d.serial, w) and std.mem.eql(u8, d.state, "device")) return .{ .serial = w };
        return .{ .serial_missing = w };
    }
    var usable: ?[]const u8 = null;
    for (devices) |d| {
        if (!std.mem.eql(u8, d.state, "device")) continue;
        if (usable != null) return .several;
        usable = d.serial;
    }
    if (usable) |s| return .{ .serial = s };
    if (devices.len != 0) return .{ .not_ready = devices[0] };
    return .none;
}

/// The first ABI of the device's `abilist` (comma-separated, preferred first) that `have` holds.
pub fn pickAbi(abilist: []const u8, have: []const Abi) ?Abi {
    var names = std.mem.tokenizeAny(u8, abilist, ", \r\n");
    while (names.next()) |name| {
        for (have) |a| if (std.mem.eql(u8, a.androidName(), name)) return a;
    }
    return null;
}

/// How long the APK run waits for its log line.
const log_wait_ms = 20_000;

/// What the command line asks for: exes to run, or an APK.
const Args = struct {
    platform_tools: ?[]const u8 = null,
    exes: []const Exe,
    apk: ?Apk = null,
};

/// An APK to install and start, and the log line that says its native side ran.
const Apk = struct { path: []const u8, package: []const u8, tag: []const u8, expect: []const u8 };

/// A test exe and the ABI it was built for.
const Exe = struct { abi: Abi, path: []const u8 };

/// The arguments after the program name; null unless they are an optional `--platform-tools <dir>` and either at least one
/// `--exe <abi> <path>` or one `--apk <path> <package> <tag> <text>`.
fn parseArgs(arena: Allocator, argv: []const []const u8) !?Args {
    var args: Args = .{ .exes = &.{} };
    var exes: std.ArrayList(Exe) = .empty;
    var i: usize = 0;
    while (i < argv.len) {
        if (std.mem.eql(u8, argv[i], "--platform-tools") and i + 1 < argv.len) {
            args.platform_tools = argv[i + 1];
            i += 2;
        } else if (std.mem.eql(u8, argv[i], "--exe") and i + 2 < argv.len) {
            const abi = std.meta.stringToEnum(Abi, argv[i + 1]) orelse return null;
            try exes.append(arena, .{ .abi = abi, .path = argv[i + 2] });
            i += 3;
        } else if (std.mem.eql(u8, argv[i], "--apk") and i + 4 < argv.len and args.apk == null) {
            args.apk = .{ .path = argv[i + 1], .package = argv[i + 2], .tag = argv[i + 3], .expect = argv[i + 4] };
            i += 5;
        } else return null;
    }
    if ((exes.items.len == 0) == (args.apk == null)) return null;
    args.exes = exes.items;
    return args;
}

/// Where the platform tools are when `-Dandroid-platform-tools` is not given: the pinned SDK under `C:\tools` (reached as
/// `/mnt/c/tools` from WSL), as wgz's `-Dandroid-ndk` pins the NDK.
const default_platform_tools = if (builtin.os.tag == .windows) "C:\\tools\\android-sdk\\platform-tools" else "/mnt/c/tools/android-sdk/platform-tools";

/// `adb` or `adb.exe` in `dir`, if either exists.
fn adbIn(arena: Allocator, io: std.Io, dir: []const u8) !?[]const u8 {
    for ([_][]const u8{ "adb", "adb.exe" }) |name| {
        const p = try std.fs.path.join(arena, &.{ dir, name });
        std.Io.Dir.cwd().access(io, p, .{}) catch continue;
        return p;
    }
    return null;
}

/// The `adb` to use (see the file comment), or null with nothing found.
fn findAdb(arena: Allocator, io: std.Io, env: *const std.process.Environ.Map, platform_tools: ?[]const u8) !?[]const u8 {
    if (platform_tools) |dir| return adbIn(arena, io, dir);
    if (try adbIn(arena, io, default_platform_tools)) |p| return p;
    var dirs = std.mem.tokenizeScalar(u8, env.get("PATH") orelse "", std.fs.path.delimiter);
    while (dirs.next()) |dir| if (try adbIn(arena, io, dir)) |p| return p;
    return null;
}

/// Whether `logcat -d -s` output `out` has a line under `tag` that holds `text`.
pub fn logHas(out: []const u8, tag: []const u8, text: []const u8) bool {
    var lines = std.mem.splitScalar(u8, out, '\n');
    while (lines.next()) |line| {
        const at = std.mem.indexOf(u8, line, text) orelse continue;
        const head = line[0..at];
        // `<date> <time> <pid> <tid> <level> <tag>: <text>`
        const colon = std.mem.lastIndexOf(u8, head, ": ") orelse continue;
        if (std.mem.endsWith(u8, head[0..colon], tag) and (colon == tag.len or head[colon - tag.len - 1] == ' ')) return true;
    }
    return false;
}

/// A finished command's output and exit code (255 for a signal).
const Ran = struct { out: []const u8, err: []const u8, code: u8 };

fn run(arena: Allocator, io: std.Io, argv: []const []const u8) !Ran {
    const r = try std.process.run(arena, io, .{ .argv = argv });
    return .{ .out = r.stdout, .err = r.stderr, .code = switch (r.term) {
        .exited => |c| c,
        else => 255,
    } };
}

/// Prints to stderr and exits 1.
fn fail(comptime fmt: []const u8, args: anytype) noreturn {
    std.debug.print("test-android: " ++ fmt ++ "\n", args);
    std.process.exit(1);
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    const env = init.environ_map;
    const argv = try init.minimal.args.toSlice(arena);
    const args = (try parseArgs(arena, argv[1..])) orelse fail("usage: android_test [--platform-tools <dir>] ((--exe <abi> <path>)... | --apk <path> <package> <log tag> <text>)", .{});

    const adb = (try findAdb(arena, io, env, args.platform_tools)) orelse if (args.platform_tools) |dir|
        fail("no adb in {s} (-Dandroid-platform-tools)", .{dir})
    else
        fail("adb not found in {s} or on PATH; pass -Dandroid-platform-tools=<dir>", .{default_platform_tools});

    const listed = run(arena, io, &.{ adb, "devices" }) catch |e| fail("{s} devices: {t}", .{ adb, e });
    if (listed.code != 0) fail("{s} devices exited {d}: {s}", .{ adb, listed.code, listed.err });
    var dev_buf: [32]Device = undefined;
    const serial = switch (chooseDevice(parseDevices(listed.out, &dev_buf), env.get("ANDROID_SERIAL"))) {
        .serial => |s| s,
        .none => fail("no device attached ({s} devices lists none): start the emulator or connect a phone", .{adb}),
        .not_ready => |d| fail("device {s} is {s}, not ready ({s} devices)", .{ d.serial, d.state, adb }),
        .serial_missing => |s| fail("ANDROID_SERIAL={s} is not an attached device ({s} devices)", .{ s, adb }),
        .several => fail("several devices attached ({s} devices): set ANDROID_SERIAL to one", .{adb}),
    };

    if (args.apk) |apk| return runApk(arena, io, adb, serial, apk);

    const props = try run(arena, io, &.{ adb, "-s", serial, "shell", "-T", "getprop ro.product.cpu.abilist; getprop ro.build.version.sdk; getprop ro.product.model" });
    if (props.code != 0) fail("{s}: getprop exited {d}: {s}", .{ serial, props.code, props.err });
    var prop_lines = std.mem.splitScalar(u8, props.out, '\n');
    const abilist = std.mem.trim(u8, prop_lines.next() orelse "", " \r");
    const sdk = std.mem.trim(u8, prop_lines.next() orelse "", " \r");
    const model = std.mem.trim(u8, prop_lines.next() orelse "", " \r");

    const have = try arena.alloc(Abi, args.exes.len);
    for (args.exes, have) |e, *h| h.* = e.abi;
    const abi = pickAbi(abilist, have) orelse fail("{s} ({s}) runs {s}; the test exe was built for none of them (-Dandroid-abi)", .{ serial, model, abilist });
    const exe = for (args.exes) |e| {
        if (e.abi == abi) break e.path;
    } else unreachable;

    const local = try adbPath(arena, io, adb, exe);
    const remote = remote_dir ++ "/wgz_test";
    _ = try run(arena, io, &.{ adb, "-s", serial, "shell", "-T", "mkdir -p " ++ remote_dir });
    const pushed = try run(arena, io, &.{ adb, "-s", serial, "push", local, remote });
    if (pushed.code != 0) fail("{s}: adb push {s} exited {d}: {s}{s}", .{ serial, local, pushed.code, pushed.out, pushed.err });

    const ran = try run(arena, io, &.{ adb, "-s", serial, "shell", "-T", runCommand(env.get("WGZ_VK_FORCE_1_1")) });
    var lines = std.mem.splitScalar(u8, ran.out, '\n');
    while (lines.next()) |line| {
        if (line.len != 0 and !isPassLine(line)) std.debug.print("{s}\n", .{std.mem.trimEnd(u8, line, "\r")});
    }
    if (ran.err.len != 0) std.debug.print("{s}", .{ran.err});
    const where = try std.fmt.allocPrint(arena, "{s} {s} ({s}, API {s})", .{ serial, model, abi.androidName(), sdk });
    const s = parseSummary(ran.out) orelse fail("{s}: the test exe exited {d} without a summary", .{ where, ran.code });
    std.debug.print("test-android: {s}: {d} passed, {d} skipped, {d} failed\n", .{ where, s.passed, s.skipped, s.failed });
    if (s.failed != 0 or ran.code != 0) fail("{s}: failed (exit {d})", .{ where, ran.code });
}

/// The device's shell command that runs the pushed exe, given the host's `WGZ_VK_FORCE_1_1` (`force_1_1`): a `1` there puts the
/// port's devices on the Vulkan 1.1 path on the device too. Zig's runner writes everything to stderr; the shell merges it so the
/// lines keep their order.
fn runCommand(force_1_1: ?[]const u8) []const u8 {
    const prefix = "cd " ++ remote_dir ++ " && chmod 755 wgz_test && ";
    const forced = if (force_1_1) |v| std.mem.eql(u8, v, "1") else false;
    return if (forced) prefix ++ "WGZ_VK_FORCE_1_1=1 ./wgz_test 2>&1" else prefix ++ "./wgz_test 2>&1";
}

/// `path` as `adb` reads it: a Windows adb run from WSL reads Windows paths.
fn adbPath(arena: Allocator, io: std.Io, adb: []const u8, path: []const u8) ![]const u8 {
    if (!(builtin.os.tag == .linux and std.mem.endsWith(u8, adb, ".exe"))) return path;
    const w = try run(arena, io, &.{ "wslpath", "-w", path });
    if (w.code != 0) fail("wslpath -w {s}: {s}", .{ path, w.err });
    return std.mem.trimEnd(u8, w.out, "\r\n");
}

/// Installs `apk`, starts its `NativeActivity` with logcat cleared, waits for its line, and stops it.
fn runApk(arena: Allocator, io: std.Io, adb: []const u8, serial: []const u8, apk: Apk) !void {
    const installed = try run(arena, io, &.{ adb, "-s", serial, "install", "-r", "-t", try adbPath(arena, io, adb, apk.path) });
    if (installed.code != 0) fail("{s}: adb install {s} exited {d}: {s}{s}", .{ serial, apk.path, installed.code, installed.out, installed.err });
    _ = try run(arena, io, &.{ adb, "-s", serial, "logcat", "-c" });
    const component = try std.fmt.allocPrint(arena, "{s}/android.app.NativeActivity", .{apk.package});
    const started = try run(arena, io, &.{ adb, "-s", serial, "shell", "-T", "am", "start", "-W", "-n", component });
    if (started.code != 0 or std.mem.indexOf(u8, started.out, "Error") != null) fail("{s}: am start {s}: {s}{s}", .{ serial, component, started.out, started.err });
    defer _ = run(arena, io, &.{ adb, "-s", serial, "shell", "-T", "am", "force-stop", apk.package }) catch {};
    const filter = try std.fmt.allocPrint(arena, "{s}:V", .{apk.tag});
    var waited: u32 = 0;
    while (true) : (waited += 500) {
        const log = try run(arena, io, &.{ adb, "-s", serial, "logcat", "-d", "-s", filter });
        if (logHas(log.out, apk.tag, apk.expect)) {
            std.debug.print("test-android-apk: {s}: {s} logged \"{s}\"\n", .{ serial, apk.package, apk.expect });
            return;
        }
        if (waited >= log_wait_ms) fail("{s}: {s} started but logged no \"{s}\" under {s} in {d} ms; its log:\n{s}", .{ serial, apk.package, apk.expect, apk.tag, log_wait_ms, log.out });
        try io.sleep(.fromMilliseconds(500), .awake);
    }
}

test "runCommand passes WGZ_VK_FORCE_1_1=1 on to the device, and nothing else" {
    try std.testing.expectEqualStrings("cd /data/local/tmp/wgz-test && chmod 755 wgz_test && ./wgz_test 2>&1", runCommand(null));
    try std.testing.expectEqualStrings("cd /data/local/tmp/wgz-test && chmod 755 wgz_test && ./wgz_test 2>&1", runCommand("0"));
    try std.testing.expectEqualStrings("cd /data/local/tmp/wgz-test && chmod 755 wgz_test && WGZ_VK_FORCE_1_1=1 ./wgz_test 2>&1", runCommand("1"));
}

test "parseSummary reads Zig's runner, all passed or not, and the port's runner" {
    try std.testing.expectEqual(Summary{ .passed = 393, .skipped = 0, .failed = 0 }, parseSummary("1/393 a...OK\nAll 393 tests passed.\n").?);
    try std.testing.expectEqual(Summary{ .passed = 375, .skipped = 13, .failed = 5 }, parseSummary("x...FAIL (NoAdapter)\r\n375 passed; 13 skipped; 5 failed.\r\n2 errors were logged.\n").?);
    try std.testing.expectEqual(Summary{ .passed = 300, .skipped = 12, .failed = 1 }, parseSummary("port: 300 passed, 1 failed, 10 tests skipped, see src/port/skips.zig (2 more skipped themselves)\n").?);
}

test "parseSummary: none when the exe died before its summary, or the line only looks like one" {
    try std.testing.expectEqual(@as(?Summary, null), parseSummary("1/393 a...OK\n2/393 b...thread 1 panic: reached unreachable\n"));
    try std.testing.expectEqual(@as(?Summary, null), parseSummary("All tests passed.\nx passed; 1 skipped; 0 failed.\n3 passed; 1 skipped; 0 failed. extra\n"));
}

test "isPassLine: only `i/n name...OK`" {
    try std.testing.expect(isPassLine("12/393 gpu_tests.test.x...OK"));
    try std.testing.expect(isPassLine("12/393 gpu_tests.test.x...OK\r"));
    try std.testing.expect(!isPassLine("12/393 gpu_tests.test.x...SKIP"));
    try std.testing.expect(!isPassLine("OK"));
    try std.testing.expect(!isPassLine("/393 x...OK"));
    try std.testing.expect(!isPassLine("trap: i32 div 1 by 0 ...OK and a/b...OK"));
}

test "parseDevices skips the header and daemon lines" {
    var buf: [4]Device = undefined;
    const out = "* daemon not running; starting now at tcp:5037\n* daemon started successfully\nList of devices attached\r\nemulator-5554\tdevice\r\nR5CX\tunauthorized\n\n";
    const got = parseDevices(out, &buf);
    try std.testing.expectEqual(@as(usize, 2), got.len);
    try std.testing.expectEqualStrings("emulator-5554", got[0].serial);
    try std.testing.expectEqualStrings("device", got[0].state);
    try std.testing.expectEqualStrings("R5CX", got[1].serial);
    try std.testing.expectEqualStrings("unauthorized", got[1].state);
    try std.testing.expectEqual(@as(usize, 0), parseDevices("List of devices attached\n\n", &buf).len);
    try std.testing.expectEqual(@as(usize, 1), parseDevices(out, buf[0..1]).len);
}

test "chooseDevice: the only usable one, ANDROID_SERIAL's, or why none" {
    const emu: Device = .{ .serial = "emulator-5554", .state = "device" };
    const phone: Device = .{ .serial = "R5CX", .state = "device" };
    const locked: Device = .{ .serial = "R5CX", .state = "unauthorized" };
    try std.testing.expectEqual(Choice.none, chooseDevice(&.{}, null));
    try std.testing.expectEqualStrings("emulator-5554", chooseDevice(&.{ locked, emu }, null).serial);
    try std.testing.expectEqualStrings("R5CX", chooseDevice(&.{locked}, null).not_ready.serial);
    try std.testing.expectEqual(Choice.several, chooseDevice(&.{ emu, phone }, null));
    try std.testing.expectEqualStrings("R5CX", chooseDevice(&.{ emu, phone }, "R5CX").serial);
    try std.testing.expectEqualStrings("R5CX", chooseDevice(&.{ emu, locked }, "R5CX").serial_missing);
}

test "pickAbi follows the device's order among the exes there are" {
    try std.testing.expectEqual(Abi.x86_64, pickAbi("x86_64,arm64-v8a\r\n", &.{ .arm64, .x86_64 }).?);
    try std.testing.expectEqual(Abi.arm64, pickAbi("x86_64,arm64-v8a", &.{.arm64}).?);
    try std.testing.expectEqual(Abi.arm64, pickAbi("arm64-v8a,armeabi-v7a,armeabi", &.{ .x86_64, .arm64 }).?);
    try std.testing.expectEqual(@as(?Abi, null), pickAbi("arm64-v8a", &.{.x86_64}));
}

test "parseArgs: optional platform tools, then one or more exes" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = (try parseArgs(arena.allocator(), &.{ "--platform-tools", "/pt", "--exe", "x86_64", "/a", "--exe", "arm64", "/b" })).?;
    try std.testing.expectEqualStrings("/pt", a.platform_tools.?);
    try std.testing.expectEqual(@as(usize, 2), a.exes.len);
    try std.testing.expectEqual(Abi.arm64, a.exes[1].abi);
    try std.testing.expectEqualStrings("/b", a.exes[1].path);
    try std.testing.expectEqual(@as(?Args, null), try parseArgs(arena.allocator(), &.{}));
    try std.testing.expectEqual(@as(?Args, null), try parseArgs(arena.allocator(), &.{ "--exe", "mips", "/a" }));
    try std.testing.expectEqual(@as(?Args, null), try parseArgs(arena.allocator(), &.{ "--exe", "x86_64" }));
}

test "parseArgs: an APK with its package and the log line, instead of exes" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = (try parseArgs(arena.allocator(), &.{ "--apk", "/d.apk", "dev.wgz.demo", "wgz_demo", "native side up" })).?;
    try std.testing.expectEqual(@as(usize, 0), a.exes.len);
    try std.testing.expectEqualStrings("/d.apk", a.apk.?.path);
    try std.testing.expectEqualStrings("dev.wgz.demo", a.apk.?.package);
    try std.testing.expectEqualStrings("wgz_demo", a.apk.?.tag);
    try std.testing.expectEqualStrings("native side up", a.apk.?.expect);
    try std.testing.expectEqual(@as(?Args, null), try parseArgs(arena.allocator(), &.{ "--apk", "/d.apk", "dev.wgz.demo", "wgz_demo" }));
    try std.testing.expectEqual(@as(?Args, null), try parseArgs(arena.allocator(), &.{ "--apk", "/d.apk", "p", "t", "x", "--exe", "x86_64", "/a" }));
}

test "logHas finds the line under its tag in `logcat -d -s` output" {
    const out = "--------- beginning of main\n12-07 04:10:00.000  1234  1234 I wgz_demo: native side up on wgpu_native, instance ok\r\n";
    try std.testing.expect(logHas(out, "wgz_demo", "native side up"));
    try std.testing.expect(!logHas(out, "wgz", "native side up"));
    try std.testing.expect(!logHas(out, "wgz_demo", "window created"));
}
